using Prism.Controls;

namespace Prism.Tests;

/// <summary>PrismTheme.System and PrismTree.SetSystemColors (Y2, 01M9V871S, ABI 5.3): the pixel seam paints in the colours the host reports.</summary>
public class SystemColorsTests
{
    private static readonly SystemColors Dark = new(0x121212, 0xEEEEEE, 0x3584E4, 0xFF6B6B, 0x9EB1FF, 0x8E8E8E, 0x3A3A3A, 0x000000, Dark: true);

    private static uint Corner(PrismTree tree)
    {
        var px = tree.Pixels();
        return px.AsSpan()[(px.Height - 1) * px.Stride];
    }

    private static PrismTree NewTree()
    {
        var tree = new PrismTree();
        tree.Root = new StackPanel(tree, Orientation.Vertical, new Button(tree, "OK"));
        return tree;
    }

    [Fact]
    public void System_theme_paints_the_reported_colours_and_a_later_report_repaints_it()
    {
        using var tree = NewTree();
        tree.LayoutPixels(240, 120, PrismTheme.System);
        Assert.Equal(0xF0F0F0u, Corner(tree)); // the built-in classic light set until the host reports

        tree.SetSystemColors(Dark);
        Assert.True(tree.FramePixels());
        Assert.Equal(0x121212u, Corner(tree));
        Assert.False(tree.FramePixels());
    }

    [Fact]
    public void A_report_before_the_first_layout_is_taken_and_a_fixed_theme_does_not_react()
    {
        using var system = NewTree();
        system.SetSystemColors(Dark);
        system.LayoutPixels(240, 120, PrismTheme.System);
        Assert.Equal(0x121212u, Corner(system));

        using var native = NewTree();
        native.LayoutPixels(240, 120, PrismTheme.Native);
        uint before = Corner(native);
        native.SetSystemColors(Dark);
        native.FramePixels();
        Assert.Equal(before, Corner(native));
    }
}
