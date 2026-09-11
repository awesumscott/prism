using System.Runtime.InteropServices;
using System.Text;
using Prism;
using Prism.Controls;
using Prism.Native;

namespace Prism.Tests;

/// <summary>Covers the last 6 class-C controls (01M1SZMYSK, c-abi.md §12): Accordion, TreeView, List,
/// TableView, Breadcrumb, ContextMenu — plus the smaller class-C omissions landed alongside them
/// (CompletionPopup.Accepted, StatusBar's initWidths ctor, PropertyGrid.Committed, Repl.OnEval).</summary>
public class ClassCRemainderTests
{
    [Fact]
    public void Every_class_C_remainder_wrapper_constructs_and_lays_out()
    {
        using var tree = new PrismTree();
        var accordion = new Accordion(tree, new[] { new Section("Alpha", new TextBlock(tree, "body")) }, singleExpand: false);
        var treeView = new TreeView(tree, new[] { new TreeNode("root", new[] { new TreeNode("child") }) });
        var list = new List(tree, new[] { "a", "b", "c" });
        var table = new TableView(tree, new[] { new Column("Name", 8) }, new[] { new[] { "x" } });
        var crumbs = new Breadcrumb(tree, new[] { new Segment("Home"), new Segment("Docs") });
        var menu = new ContextMenu(tree, new[] { new MenuItem("Open"), MenuItem.Separator(), new MenuItem("Delete") });

        var root = new StackPanel(tree, Orientation.Vertical, accordion, treeView, list, table, crumbs, menu);
        tree.Root = root;
        tree.Layout(200, 400);
        tree.Frame();
        // N7 (01M1TAHM6C): `Assert.NotNull(tree.Text())` alone only proves the call didn't throw --
        // `Text()` never returns null. Assert real, distinctive content from each control instead.
        var text = tree.Text();
        Assert.Contains("Alpha", text); // the accordion section header
        Assert.Contains("root", text); // the treeview's root label
        Assert.Contains("b", text); // the list's second item ("a" would trivially match "Alpha" too)
        Assert.Contains("Home", text); // the breadcrumb's first segment
        Assert.Contains("Open", text); // the context menu's first item
    }

    [Fact]
    public void Accordion_toggle_flips_expanded_state()
    {
        using var tree = new PrismTree();
        var accordion = new Accordion(tree, new[] { new Section("S1", new TextBlock(tree, "body")) }, singleExpand: false);
        Assert.False(accordion.IsExpanded(0));
        accordion.Toggle(0);
        Assert.True(accordion.IsExpanded(0));
    }

    [Fact]
    public void TreeView_flattens_nested_nodes_and_expand_key_reveals_children()
    {
        using var tree = new PrismTree();
        var tv = new TreeView(tree, new[] { new TreeNode("one", new[] { new TreeNode("kid") }) });
        tree.Root = tv;
        tree.Layout(20, 10);
        Assert.Equal(1, tv.RowCount); // collapsed: only "one"
        Assert.True(tv.SendKey(0xF005)); // Right: expand
        Assert.Equal(2, tv.RowCount);
        tv.SetCursor(1);
    }

    [Fact]
    public void List_Confirmed_fires_with_the_selected_index_the_index_callback_round_trip()
    {
        using var tree = new PrismTree();
        var list = new List(tree, new[] { "aa", "bb", "cc" });
        uint? fired = null;
        list.Confirmed += (_, index) => fired = index;
        list.SetSelected(2, confirm: true);
        Assert.Equal((uint)2, fired);
    }

    [Fact]
    public void TableView_row_cursor_header_click_and_key_nav_do_not_throw()
    {
        // N7 (01M1TAHM6C): this had ZERO assertions -- every call could have silently done nothing (or
        // thrown and been swallowed by a change elsewhere) and the test would still pass. Assert real,
        // revert-checkable outcomes: ClickHeader sorts (observable in the rendered row order, since there
        // is no C# getter for the sort/cursor state), and SendKey reports whether it consumed the key.
        // "z"/"q" (not "a"/"b") -- the column headers "Name"/"Val" already contain 'a', which would
        // contaminate an IndexOf-based ordering check on the whole rendered text.
        using var tree = new PrismTree();
        var table = new TableView(tree, new[] { new Column("Name", 8), new Column("Val", 4) },
            new[] { new[] { "z", "2" }, new[] { "q", "1" } });
        tree.Root = table;
        tree.Layout(30, 10);
        tree.Frame();
        var before = tree.Text();
        Assert.True(before.IndexOf('z') < before.IndexOf('q')); // unsorted: "z" row first

        table.SetRowCursor(1);
        table.ClickHeader(0); // sort ascending on "Name" -> "q" now precedes "z"
        tree.Layout(30, 10); // force a full re-render regardless of which invalidation level sort uses
        tree.Frame();
        var after = tree.Text();
        Assert.True(after.IndexOf('q') < after.IndexOf('z'));

        Assert.True(table.SendKey(0xF003)); // Down -- consumed
    }

    [Fact]
    public void Breadcrumb_Activate_fires_Invoked_with_the_right_index_and_denies_an_unheld_cap()
    {
        using var tree = new PrismTree();
        var crumbs = new Breadcrumb(tree, new[] { new Segment("Home"), new Segment("Docs", 42) });
        uint? fired = null;
        crumbs.Invoked += (_, index) => fired = index;

        crumbs.Activate(0);
        Assert.Equal((uint)0, fired);

        var ex = Assert.Throws<PrismException>(() => crumbs.Activate(1));
        Assert.Equal(PrismStatus.Denied, ex.Status);

        crumbs.Activate(1, new ushort[] { 42 });
        Assert.Equal((uint)1, fired);
    }

    [Fact]
    public void ContextMenu_move_skips_separators_and_Activate_fires_Invoked_gated_by_cap()
    {
        using var tree = new PrismTree();
        var menu = new ContextMenu(tree, new[] { new MenuItem("Open"), MenuItem.Separator(), new MenuItem("Delete", 7) });
        Assert.Equal((uint)0, menu.Highlight);

        uint? fired = null;
        menu.Invoked += (_, index) => fired = index;
        Assert.True(menu.Activate());
        Assert.Equal((uint)0, fired);

        menu.Move(1); // skips the separator -> "Delete"
        Assert.Equal((uint)2, menu.Highlight);
        Assert.False(menu.Activate()); // no cap 7 held
        Assert.Equal((uint)0, fired); // unchanged
        Assert.True(menu.Activate(new ushort[] { 7 }));
        Assert.Equal((uint)2, fired);
    }

    [Fact]
    public void CompletionPopup_registers_Accepted_via_the_new_ctx_first_trampoline()
    {
        // NOTE: CompletionPopup's C ABI surface is ctor-only (no move/accept/onKey export exists to
        // DRIVE it — a pre-existing gap, not one this wave introduced; Repl's own popup-completion seam
        // is filed, see tools/frozen/repl.zig.txt). This proves registration succeeds cleanly; the real
        // accept->trampoline path is exercised at the Zig level (cabi_test.zig).
        using var tree = new PrismTree();
        var popup = new CompletionPopup(tree, new[] { "alpha", "beta" });
        string? accepted = null;
        popup.Accepted += (_, value) => accepted = value;
        Assert.Null(accepted); // no throw on registration; nothing fired yet
    }

    [Fact]
    public void StatusBar_initWidths_ctor_constructs_and_lays_out()
    {
        using var tree = new PrismTree();
        var bar = new StatusBar(tree, new[] { "A", "B" }, new ushort[] { 5 });
        tree.Root = bar;
        tree.Layout(20, 1);
        // N7 (01M1TAHM6C): `Assert.NotNull(tree.Text())` alone only proves the call didn't throw.
        var text = tree.Text();
        Assert.Contains("A", text);
        Assert.Contains("B", text);
    }

    [Fact]
    public void PropertyGrid_Committed_fires_with_row_and_new_value()
    {
        using var tree = new PrismTree();
        var grid = new PropertyGrid(tree, new[] { new PropertyRow("Width", "100") });
        grid.SetSelected(0);
        (uint Row, string Value)? got = null;
        grid.Committed += (_, row, value) => got = (row, value);
        tree.Root = grid;
        tree.Layout(20, 5);
        tree.SetFocus(grid);
        // Enter begins the inline edit; Enter again commits (unchanged text still commits).
        Assert.True(tree.SendKey(Key.Enter));
        Assert.True(tree.SendKey(Key.Enter));
        Assert.Equal(((uint)0, "100"), got);
    }

    [Fact]
    public void Repl_OnEval_round_trips_a_real_result_through_the_out_buffer_convention()
    {
        using var tree = new PrismTree();
        var repl = new Repl(tree);
        repl.OnEval = cmd => cmd.Length > 0 ? "42" : null;
        tree.Root = repl;
        tree.Layout(20, 5);
        tree.SetFocus(repl);
        tree.SendKey('x');
        tree.SendKey(Key.Enter); // submit -> invokes OnEval -> appends "42" to the scrollback
        tree.Frame();
        Assert.Contains("42", tree.Text());
    }

    /// <summary>Minimal `IEval` double for <see cref="Trampolines_Eval_truncates_a_long_result_at_a_UTF8_code_point_boundary"/>
    /// — calls `Trampolines.Eval` directly (internal, visible via `InternalsVisibleTo`) rather than
    /// through a real `Repl`, so the ONLY truncation boundary in play is `Eval`'s own `out`/`outCap`
    /// (`PRISM_EVAL_OUT_CAP`) -- routing this through a real `Repl` would confound it with the
    /// scrollback `Console`'s own, separate, smaller per-line byte cap (256, the frozen `ReplTyped`
    /// default), which truncates independently and is not what 01M28K4R6 is about.</summary>
    private sealed class EvalDouble : IEval
    {
        public string? Result;
        public string? RaiseEval(string command) => Result;
    }

    [Fact]
    public unsafe void Trampolines_Eval_truncates_a_long_result_at_a_UTF8_code_point_boundary()
    {
        // 10 ASCII bytes + a 4-byte emoji (U+1F600, F0 9F 98 80) = 14 bytes total. `outCap` = 12 lands
        // INSIDE the emoji (after its first 2 bytes) -- the old raw-byte-count truncation
        // (`Math.Min(bytes.Length, outCap)`) copied exactly those 12 bytes, handing the caller a split
        // 4-byte sequence (2 of its 4 bytes). The fix must back `n` off to 10, excluding the whole
        // emoji rather than a fragment of it.
        const string asciiPrefix = "AAAAAAAAAA"; // 10 bytes
        var result = asciiPrefix + "\U0001F600";
        var resultBytes = Encoding.UTF8.GetBytes(result);
        Assert.Equal(14, resultBytes.Length); // sanity: the fixture is what the comment above claims
        const int outCap = 12;

        var eval = new EvalDouble { Result = result };
        var handle = GCHandle.Alloc(eval);
        try
        {
            Span<byte> outBuf = stackalloc byte[outCap];
            nuint outLen = 0xdead; // non-zero sentinel -- proves Eval actually WRITES *outLen
            byte produced;
            var evalFn = Trampolines.EvalFn; // [UnmanagedCallersOnly] forbids a direct call (CS8901) --
            // must go through the function pointer, same as native code would.
            fixed (byte* outPtr = outBuf)
            {
                produced = evalFn(0, null, 0, outPtr, (nuint)outCap, &outLen, GCHandle.ToIntPtr(handle));
            }

            Assert.Equal(1, produced);
            Assert.Equal((nuint)asciiPrefix.Length, outLen); // NOT 12 -- the whole emoji was excluded
            var decoded = Encoding.UTF8.GetString(outBuf[..(int)outLen]);
            Assert.Equal(asciiPrefix, decoded);
            Assert.DoesNotContain('�', decoded); // no replacement char -- never a split/invalid sequence
        }
        finally
        {
            handle.Free();
        }
    }
}
