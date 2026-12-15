using Prism;
using Prism.Controls;

namespace Prism.Tests;

/// <summary>A1 (ABI 5.3): the style override on the control base, Themed, the row-style and copy hooks of the row controls, the
/// TabControl and TableView part styles, and Mnemonics. The cell rows are read through <see cref="PrismTree.RowText"/>; the
/// bytes that reach a clipboard sink are Zig-side (cabi_test.zig, a fake sink) because a test process has no host.</summary>
public class StyleCopyTests
{
    [Fact]
    public void Foreground_Background_Elevation_are_on_every_control_and_a_bad_value_throws()
    {
        using var tree = new PrismTree();
        var tb = new TextBlock(tree, "x");
        var btn = new Button(tree, "OK");
        foreach (Control c in new Control[] { tb, btn })
        {
            c.Foreground = Color.Red;
            c.Background = Color.Blue;
            c.Elevation = Elevation.Flat;
            c.Foreground = Color.Default;
            c.Background = Color.Default;
            c.Elevation = Elevation.Default;
        }
        tb.Foreground = Color.SysAccent;
        Assert.Throws<PrismException>(() => tb.Foreground = (Color)250);
        Assert.Throws<PrismException>(() => tb.Elevation = (Elevation)9);
    }

    [Fact]
    public void Mnemonics_strips_the_marker_and_off_shows_the_label_as_typed()
    {
        using var tree = new PrismTree();
        var tb = new TextBlock(tree, "&Go && Stop");
        tree.Root = tb;
        tree.Layout(20, 1);
        Assert.Contains("&Go && Stop", tree.RowText(0));
        tb.Mnemonics = true;
        tree.Layout(20, 1);
        Assert.Contains("Go & Stop", tree.RowText(0));
        tb.Mnemonics = false;
        tree.Layout(20, 1);
        Assert.Contains("&Go && Stop", tree.RowText(0));
    }

    [Fact]
    public void Themed_takes_a_preset_or_a_palette_and_refuses_a_garbage_preset()
    {
        using var tree = new PrismTree();
        var themed = new Themed(tree, new TextBlock(tree, "hi"), PrismTheme.Light);
        tree.Root = themed;
        tree.Layout(6, 1);
        Assert.Contains("hi", tree.RowText(0));

        var palette = new Palette(Color.Blue, Color.Red, Color.Green, Color.Yellow, Color.Cyan, Color.Magenta, Color.White, Color.Black);
        var themed2 = new Themed(tree, new TextBlock(tree, "yo"), palette);
        tree.Root = themed2;
        tree.Layout(6, 1);
        Assert.Contains("yo", tree.RowText(0));

        Assert.Throws<PrismException>(() => new Themed(tree, new TextBlock(tree, "z"), (PrismTheme)200));
        Assert.Throws<PrismException>(() => new Themed(tree, new TextBlock(tree, "z"), new Palette((Color)250, Color.Red, Color.Red, Color.Red, Color.Red, Color.Red, Color.Red, Color.Red)));
    }

    [Fact]
    public void RowStyle_is_called_with_the_row_and_a_null_clears_it()
    {
        using var tree = new PrismTree();
        var list = new List(tree, new[] { "aa", "bb", "cc" });
        tree.Root = list;
        var seen = new HashSet<uint>();
        list.RowStyle = row =>
        {
            seen.Add(row);
            return row == 2 ? new Style(Foreground: Color.Red) : default;
        };
        tree.Layout(20, 5);
        Assert.Contains(2u, seen);
        seen.Clear();
        list.RowStyle = null;
        tree.Layout(20, 5);
        Assert.Empty(seen);
    }

    [Fact]
    public void A_throwing_RowStyle_is_parked_and_rethrown_not_a_crash()
    {
        using var tree = new PrismTree();
        var list = new List(tree, new[] { "aa" });
        tree.Root = list;
        list.RowStyle = _ => throw new InvalidOperationException("row style");
        Assert.Throws<InvalidOperationException>(() => tree.Layout(20, 3));
    }

    [Fact]
    public void RowStyle_that_re_enters_the_tree_throws_State_and_the_draw_survives()
    {
        using var tree = new PrismTree();
        var list = new List(tree, new[] { "aa", "bb" });
        tree.Root = list;
        var seen = new global::System.Collections.Generic.List<string>();
        var done = false;
        list.RowStyle = row =>
        {
            if (done) return default;
            done = true;
            // The tree is mid-paint: each of these would free or replace what is being drawn. Each throws State BEFORE touching
            // native or managed state (a different size would free the surface under the render).
            foreach (var (name, act) in new (string, Action)[]
            {
                ("Layout", () => tree.Layout(30, 9)),
                ("Frame", () => tree.Frame()),
                ("LayoutPixels", () => tree.LayoutPixels(100, 40)),
                ("FramePixels", () => tree.FramePixels()),
                ("SetFocus", () => tree.SetFocus(list)),
                ("SetSystemColors", () => tree.SetSystemColors(default)),
                ("Dispose", () => tree.Dispose()),
            })
            {
                var ex = Assert.Throws<PrismException>(act);
                Assert.Equal(PrismStatus.State, ex.Status);
                seen.Add(name);
            }
            return default;
        };
        tree.Layout(20, 5);
        Assert.Equal(7, seen.Count);
        // The guard lifted: the same calls work from outside the callback, and the tree is still alive.
        tree.Layout(30, 9);
        tree.Frame();
    }

    [Fact]
    public void Copy_chord_runs_CopyText_and_reports_the_clipboard_result_to_Copied()
    {
        using var tree = new PrismTree();
        var list = new List(tree, new[] { "aa", "bb" });
        tree.Root = list;
        tree.Layout(20, 4);
        tree.SetFocus(list);
        list.SetSelected(1);
        var ctrlC = Key.Chord(PrismKey.C, PrismMods.Ctrl);

        ClipboardResult? got = null;
        list.Copied += (_, r) => got = r;
        Assert.True(tree.SendKey(ctrlC));
        Assert.Equal(ClipboardResult.Unsupported, got); // a test process has no clipboard host: the toolkit slot only

        got = null;
        var asked = 0;
        list.CopyText = () => { asked++; return "custom ✓"; };
        Assert.True(tree.SendKey(ctrlC));
        Assert.Equal(1, asked);
        Assert.Equal(ClipboardResult.Unsupported, got);

        got = null;
        list.CopyText = () => null; // writes nothing: consumed, no result
        Assert.True(tree.SendKey(ctrlC));
        Assert.Null(got);

        list.CopyText = null;
        list.Copy = CopyMode.Off;
        Assert.False(tree.SendKey(ctrlC)); // not consumed
        list.Copy = CopyMode.Selection;
        Assert.True(tree.SendKey(ctrlC));
    }

    [Fact]
    public void Part_styles_on_TableView_and_TabControl_validate_their_arguments()
    {
        using var tree = new PrismTree();
        var table = new TableView(tree, new[] { new Column("A", 4), new Column("B", 4) }, new[] { new[] { "1", "2" } });
        table.SetHeaderStyle(Color.Red, Color.Default);
        table.SetColumnStyle(1, Color.Magenta);
        Assert.Throws<PrismException>(() => table.SetColumnStyle(2, Color.Red));
        Assert.Throws<PrismException>(() => table.SetHeaderStyle((Color)250));

        var tabs = new TabControl(tree, new[] { new TabPage("One", new TextBlock(tree, "p1")), new TabPage("Two", new TextBlock(tree, "p2")) });
        tabs.SetSelectedTabStyle(Color.Red, Color.Blue);
        Assert.Throws<PrismException>(() => tabs.SetSelectedTabStyle((Color)250));
    }
}
