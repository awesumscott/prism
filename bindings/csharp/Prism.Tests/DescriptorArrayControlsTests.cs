using Prism;
using Prism.Controls;
using Prism.Native;
using Prism.Signals;

namespace Prism.Tests;

/// <summary>Covers the class-C descriptor-array controls (c-abi.md §12 / src/cabi/spec.zig, 01M1ST0DX):
/// ComboBox, CompletionPopup, StatusBar, PropertyGrid, RichText, TabControl, and Grid.</summary>
public class DescriptorArrayControlsTests
{
    [Fact]
    public void Every_descriptor_array_wrapper_constructs_and_lays_out()
    {
        using var tree = new PrismTree();
        var combo = new ComboBox(tree, "Fruit", new[] { "Apple", "Banana", "Cherry" });
        var popup = new CompletionPopup(tree, new[] { "one", "two" });
        var status = new StatusBar(tree, new[] { "left", "right" });
        var grid = new PropertyGrid(tree, new[] { new PropertyRow("name", "value") });
        var rich = new RichText(tree, new[] { new RichTextRun("hi", Color.Red), new RichTextRun(" there") });
        var tabs = new TabControl(tree, new[] { new TabPage("T0", new TextBlock(tree, "P0")), new TabPage("T1", new TextBlock(tree, "P1")) });
        var grid2 = new Grid(
            tree,
            new[] { Track.Fixed(4), Track.Star(1) },
            new[] { Track.Auto },
            new Control[] { new TextBlock(tree, "a"), new TextBlock(tree, "b") },
            new[] { new GridPos(0, 0), new GridPos(0, 1) });

        var root = new StackPanel(tree, Orientation.Vertical, combo, popup, status, grid, rich, tabs, grid2);
        tree.Root = root;
        tree.Layout(200, 400);
        tree.Frame();
        var text = tree.Text();
        // This construct-and-lay-out pass is the ONLY coverage PropertyGrid/RichText/StatusBar/
        // CompletionPopup get outside their own dedicated tests — a real per-control assertion each,
        // not just "nothing threw" (Enix's debugging.md §Diagnostic integrity).
        Assert.Contains("name", text); // PropertyGrid's one row ({name,value})
        Assert.Contains("hi", text); // RichText's first run's literal text
        Assert.Contains("left", text); // StatusBar's first pane label
        Assert.Contains("one", text); // CompletionPopup's first candidate
    }

    [Fact]
    public void ComboBox_set_index_fires_Changed_and_bind_guards_the_raw_setter()
    {
        using var tree = new PrismTree();
        var combo = new ComboBox(tree, "Fruit", new[] { "Apple", "Banana", "Cherry", "Date" });
        uint? last = null;
        combo.Changed += (_, v) => last = v;

        combo.Index = 2;
        Assert.Equal((uint)2, last);

        var sig = new UIntSignal(tree, 0);
        combo.BindIndex(sig);
        var ex = Assert.Throws<PrismException>(() => combo.Index = 1);
        Assert.Equal(PrismStatus.State, ex.Status);
        combo.UnbindIndex();
        combo.Index = 1; // fine once unbound
    }

    [Fact]
    public void ComboBox_with_zero_items_constructs_and_renders_without_crashing()
    {
        using var tree = new PrismTree();
        var combo = new ComboBox(tree, "Empty", Array.Empty<string>());
        tree.Root = combo;
        tree.Layout(20, 1);
        Assert.Contains("▼", tree.Text()); // painted its drop arrow without crashing on items[selectedIndex()]
    }

    [Fact]
    public void TabControl_set_selected_switches_the_shown_page_and_bind_guards_the_raw_setter()
    {
        using var tree = new PrismTree();
        var p0 = new TextBlock(tree, "PageZeroContent");
        var p1 = new TextBlock(tree, "PageOneContent");
        var tabs = new TabControl(tree, new[] { new TabPage("Tab0", p0), new TabPage("Tab1", p1) });
        tree.Root = tabs;
        tree.Layout(40, 4);
        Assert.Contains("PageZeroContent", tree.Text());
        Assert.DoesNotContain("PageOneContent", tree.Text());

        tabs.Selected = 1;
        tree.Frame();
        Assert.Contains("PageOneContent", tree.Text());
        Assert.DoesNotContain("PageZeroContent", tree.Text());

        var sig = new UIntSignal(tree, 0);
        tabs.BindSelected(sig);
        var ex = Assert.Throws<PrismException>(() => tabs.Selected = 0);
        Assert.Equal(PrismStatus.State, ex.Status);
        tabs.UnbindSelected();
        tabs.Selected = 0; // fine once unbound
    }

    /// <summary>The C# Grid wrapper rebuilds `examples/app_tree.zig`'s own grid — cols `[Fixed(9),
    /// Star(1)]`, 6 `Auto` rows, the same 12 label/value children in the same (row, col) placement — and
    /// its rendered <see cref="PrismTree.Text"/> must match the Zig-side dump byte for byte.
    ///
    /// The expected constant below was produced by temporarily adding `zig_surf.dumpPlain();` right
    /// after building `zig_buf`/`zig_len` in the Zig-side half of
    /// `src/cabi/cabi_test.zig`'s "cabi: a Grid built via the C ABI renders the SAME rows as
    /// examples/app_tree.zig's own Grid" test, then running
    /// `ZIG_LOCAL_CACHE_DIR=$HOME/.cache/enix/local zig build test -Dtest-filter="Grid built via the C
    /// ABI"` from `prism` and capturing its `|...|`-bracketed stdout (one line per row); the
    /// temporary print was removed again afterward — that Zig test is itself the proof this dump matches
    /// the REAL `app_tree.zig` tree, so this C# test only needs to prove the C# Grid wrapper reproduces
    /// the SAME bytes through the generated bindings.</summary>
    [Fact]
    public void Grid_rebuilds_app_tree_zig_and_matches_its_row_dump_byte_for_byte()
    {
        using var tree = new PrismTree();

        var lStatus = new TextBlock(tree, "status");
        var vStatus = new TextBlock(tree, "status: idle"); // the status Signal's initial value
        var lUni = new TextBlock(tree, "unicode");
        var vUni = new TextBlock(tree, "日本 café ☕ 😀 🇺🇸"); // byte-for-byte the same literal as app_tree.zig's v_uni
        var lSave = new TextBlock(tree, "save");
        var btnSave = new Button(tree, "Save");
        var lDel = new TextBlock(tree, "delete");
        var btnDel = new Button(tree, "Delete");
        var lKey = new TextBlock(tree, "api key");
        var vKey = new TextBlock(tree, "sk-•••"); // cell render shows it regardless of tombstone/observe_cap (semantic-only)
        var lOpt = new TextBlock(tree, "options");
        var cbWrap = new Checkbox(tree, "wrap text", false);

        var grid = new Grid(
            tree,
            new[] { Track.Fixed(9), Track.Star(1) },
            new[] { Track.Auto, Track.Auto, Track.Auto, Track.Auto, Track.Auto, Track.Auto },
            new Control[] { lStatus, vStatus, lUni, vUni, lSave, btnSave, lDel, btnDel, lKey, vKey, lOpt, cbWrap },
            new[]
            {
                new GridPos(0, 0), new GridPos(0, 1),
                new GridPos(1, 0), new GridPos(1, 1),
                new GridPos(2, 0), new GridPos(2, 1),
                new GridPos(3, 0), new GridPos(3, 1),
                new GridPos(4, 0), new GridPos(4, 1),
                new GridPos(5, 0), new GridPos(5, 1),
            });

        tree.Root = grid;
        tree.Layout(60, 6);

        var expected = string.Join("\n", new[]
        {
            "status   status: idle                                       ",
            "unicode  日本 café ☕ 😀 🇺🇸                                 ",
            "save     [ Save ]                                           ",
            "delete   [ Delete ]                                         ",
            "api key  sk-•••                                             ",
            "options  ☐ wrap text                                        ",
        });

        Assert.Equal(expected, tree.Text());
    }

    [Fact]
    public unsafe void Grid_rejects_a_children_placement_length_mismatch()
    {
        using var tree = new PrismTree();

        // Managed side: Grid's own generated ctor validates children.Length == placement.Length (BUG-A's
        // C# twin, 01M1T2JKAH) -- a real ArgumentException, not just a round-trip PrismException.
        var ex = Assert.Throws<ArgumentException>(() => new Grid(
            tree,
            Array.Empty<Track>(),
            Array.Empty<Track>(),
            Array.Empty<Control>(),
            new[] { new GridPos(0, 0) }));
        Assert.Contains("children", ex.Message);

        // Native side: the SAME mismatch, called directly through NativeMethods (bypassing the wrapper
        // entirely), must still be rejected by prism_grid_new itself (BUG-A) -- PRISM_ERR_ARG.
        var placementArr = new[] { new PrismGridPos { row = 0, col = 0 } };
        fixed (PrismGridPos* p = placementArr)
        {
            var handle = NativeMethods.prism_grid_new(tree.Handle, null, 0, null, 0, null, 0, p, 1);
            Assert.Equal(0, handle);
        }
        Assert.Equal((int)PrismStatus.Arg, NativeMethods.prism_tree_last_error(tree.Handle));
    }

    [Fact]
    public void Generated_ctors_throw_ArgumentNullException_on_a_null_array_not_NullReferenceException()
    {
        // The review NIT (01M1T2JKAH/01M1T5HZV): a null array ctor arg must fail with a real
        // ArgumentNullException naming the parameter, not an NRE deeper inside Create(). Exercised across
        // every array ArgKind shape: .children (ComboBox has none; use StackPanel instead), .items_str,
        // and .items_struct.
        using var tree = new PrismTree();
        Assert.Throws<ArgumentNullException>(() => new ComboBox(tree, "x", null!));
        Assert.Throws<ArgumentNullException>(() => new RichText(tree, null!));
        Assert.Throws<ArgumentNullException>(() => new StackPanel(tree, Orientation.Vertical, null!));
    }
}
