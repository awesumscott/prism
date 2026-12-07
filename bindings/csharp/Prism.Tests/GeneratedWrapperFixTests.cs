using System.Reflection;
using Prism;
using Prism.Controls;
using Prism.Native;
using Prism.Signals;

namespace Prism.Tests;

/// <summary>01M970B8N: generated and frozen wrappers -- setters rethrow what their callback parked, the
/// minor-version gate, Repl.OnCandidates unwiring, Clicked / Context registration failures, TableView row
/// validation.</summary>
public class GeneratedWrapperFixTests
{
    // ---- 1. setters rethrow ------------------------------------------------------------------------------

    [Fact]
    public void A_Slider_Value_setter_throws_what_its_ValueChanged_handler_threw_and_nothing_stays_parked()
    {
        using var tree = new PrismTree();
        var slider = new Slider(tree, 0, 10, 1, 0);
        tree.Root = slider;
        tree.Layout(20, 1);
        var boom = new InvalidOperationException("boom");
        slider.Changed += (_, _) => throw boom;

        var ex = Assert.Throws<InvalidOperationException>(() => slider.Value = 7);
        Assert.Same(boom, ex);
        tree.Frame(); // the next unrelated call is clean: the exception was not left parked
    }

    [Fact]
    public void A_TextArea_Text_setter_throws_what_its_Changed_handler_threw()
    {
        using var tree = new PrismTree();
        var area = new TextArea(tree);
        tree.Root = area;
        tree.Layout(20, 4);
        var boom = new InvalidOperationException("boom");
        area.Changed += (_, _) => throw boom;
        Assert.Same(boom, Assert.Throws<InvalidOperationException>(() => area.Text = "x"));
        tree.Frame();
    }

    [Fact]
    public void A_List_SetSelected_with_confirm_throws_what_its_Confirmed_handler_threw()
    {
        using var tree = new PrismTree();
        var list = new List(tree, new[] { "a", "b" });
        tree.Root = list;
        tree.Layout(20, 3);
        var boom = new InvalidOperationException("boom");
        list.Confirmed += (_, _) => throw boom;
        Assert.Same(boom, Assert.Throws<InvalidOperationException>(() => list.SetSelected(1, confirm: true)));
        tree.Frame();
    }

    // ---- 2. the minor gate -------------------------------------------------------------------------------

    [Fact]
    public void A_native_minor_below_the_generated_AbiMinor_is_a_PrismAbiException_and_an_equal_or_higher_one_passes()
    {
        uint major = NativeMethods.AbiMajor << 16;
        var ex = Assert.Throws<PrismAbiException>(() => NativeMethods.CheckAbi(major | 2u, requiredMinor: 3u));
        Assert.Equal(2u, ex.ActualMinor);
        Assert.Equal(3u, ex.ExpectedMinor);
        NativeMethods.CheckAbi(major | 3u, requiredMinor: 3u);
        NativeMethods.CheckAbi(major | 4u, requiredMinor: 3u);
        Assert.True(NativeMethods.NativeAbiMinor >= NativeMethods.AbiMinor); // the loaded library meets its own binding
    }

    // ---- 3. Repl.OnCandidates = null ---------------------------------------------------------------------

    [Fact]
    public void Unwiring_OnCandidates_releases_Tab_to_OnComplete_and_keeps_the_adopted_popup()
    {
        using var tree = new PrismTree();
        var repl = new Repl(tree);
        repl.OnComplete = prefix => prefix == "he" ? "llo" : null;
        repl.OnCandidates = _ => new[] { "alpha" };
        var popup = repl.Popup;
        Assert.NotNull(popup);
        tree.Root = repl;
        tree.Layout(40, 5);

        repl.OnCandidates = null;
        Assert.Same(popup, repl.Popup);
        repl.SendKey('h');
        repl.SendKey('e');
        repl.SendKey(Key.Tab);
        tree.Frame();
        Assert.Contains("hello", tree.Text()); // OnComplete fired: the popup seam no longer consumes Tab

        repl.OnCandidates = _ => new[] { "alpha" }; // and it can be wired again, to the same popup
        Assert.Same(popup, repl.Popup);
    }

    // ---- 4. Clicked registration failure -----------------------------------------------------------------

    [Fact]
    public void A_Clicked_whose_native_registration_is_refused_releases_its_action_slot()
    {
        using var tree = new PrismTree();
        var button = new Button(tree, "b");
        button.AddAction(Verb.Toggle, 0);
        button.AddAction(Verb.SetValue, 0);
        button.AddAction(Verb.Focus, 0);
        button.AddAction(Verb.Scroll, 0); // native table full; no managed slot used (no handler)
        Assert.Equal(0, UsedSlots(button));

        var ex = Assert.Throws<PrismException>(() => button.Clicked += _ => { });
        Assert.Equal(PrismStatus.Full, ex.Status);
        Assert.Equal(0, UsedSlots(button));
    }

    private static int UsedSlots(Control c) =>
        ((Action<Control>?[])typeof(Control).GetField("_actionSlots", BindingFlags.Instance | BindingFlags.NonPublic)!.GetValue(c)!)
        .Count(s => s is not null);

    // ---- 5. Context registration failure -----------------------------------------------------------------

    private sealed class ContextProbe : Control
    {
        public Action<ContextProbe, int?, ushort, ushort>? Field;

        public ContextProbe(PrismTree tree, nint handle) : base(tree, handle) { }

        public void Add(Action<ContextProbe, int?, ushort, ushort> h, Action<bool> setHook) => AddContextHandler(ref Field, h, setHook);

        public void Remove(Action<ContextProbe, int?, ushort, ushort> h, Action<bool> setHook) => RemoveContextHandler(ref Field, h, setHook);
    }

    private static unsafe ContextProbe NewProbe(PrismTree tree)
    {
        var bytes = "x"u8.ToArray();
        fixed (byte* p = bytes)
        {
            return new ContextProbe(tree, PrismTree.CheckHandle(tree, NativeMethods.prism_textblock_new(tree.Handle, p, 1), "probe"));
        }
    }

    [Fact]
    public void A_Context_add_whose_hook_registration_throws_leaves_the_event_empty_and_can_be_retried()
    {
        using var tree = new PrismTree();
        var probe = NewProbe(tree);
        var hookCalls = new List<bool>();
        Action<ContextProbe, int?, ushort, ushort> handler = (_, _, _, _) => { };

        Assert.Throws<PrismException>(() => probe.Add(handler, on => { hookCalls.Add(on); throw new PrismException(PrismStatus.Full, "no"); }));
        Assert.Null(probe.Field); // nothing stranded on a hook that never installed

        probe.Add(handler, on => hookCalls.Add(on)); // the retry registers again
        Assert.Equal(new[] { true, true }, hookCalls);
        Assert.NotNull(probe.Field);

        probe.Add(handler, on => hookCalls.Add(on)); // a second handler does not re-register
        Assert.Equal(2, hookCalls.Count);

        probe.Remove(handler, on => hookCalls.Add(on));
        Assert.Equal(2, hookCalls.Count); // one handler still subscribed: hook stays
        probe.Remove(handler, on => hookCalls.Add(on));
        Assert.Equal(new[] { true, true, false }, hookCalls);
    }

    // ---- 7. calls that fire callbacks rethrow what the callback parked (review batch 6, C1) -------------

    private static readonly InvalidOperationException Boom = new("boom");

    [Fact]
    public void Breadcrumb_Activate_throws_what_its_Invoked_handler_threw()
    {
        using var tree = new PrismTree();
        var crumbs = new Breadcrumb(tree, new[] { new Segment("Home") });
        crumbs.Invoked += (_, _) => throw Boom;
        Assert.Same(Boom, Assert.Throws<InvalidOperationException>(() => crumbs.Activate(0)));
    }

    [Fact]
    public void ContextMenu_Activate_throws_what_its_Invoked_handler_threw()
    {
        using var tree = new PrismTree();
        var menu = new ContextMenu(tree, new[] { new MenuItem("Open") });
        menu.Invoked += (_, _) => throw Boom;
        Assert.Same(Boom, Assert.Throws<InvalidOperationException>(() => menu.Activate()));
    }

    [Fact]
    public void TableView_SendKey_throws_what_its_CellInvoked_handler_threw()
    {
        using var tree = new PrismTree();
        var table = new TableView(tree, new[] { new Column("Name", 8), new Column("Act", 6) },
            new[] { new[] { "a", "" } }, new[] { new CellButton(0, 1, "Go") });
        tree.Root = table;
        tree.Layout(30, 10);
        tree.Frame();
        table.CellInvoked += (_, _, _) => throw Boom;
        Assert.True(table.SendKey(Key.Right)); // into the control column
        Assert.Same(Boom, Assert.Throws<InvalidOperationException>(() => table.SendKey(Key.Enter)));
        tree.Frame();
    }

    [Fact]
    public void Repl_SendKey_throws_what_its_OnEval_handler_threw()
    {
        using var tree = new PrismTree();
        var repl = new Repl(tree);
        repl.OnEval = _ => throw Boom;
        tree.Root = repl;
        tree.Layout(20, 5);
        tree.SetFocus(repl);
        repl.SendKey('x');
        Assert.Same(Boom, Assert.Throws<InvalidOperationException>(() => repl.SendKey(Key.Enter)));
        tree.Frame();
    }

    // ---- 8. the real Context registration (not the probe) ------------------------------------------------

    [Fact]
    public void TreeView_and_TableView_Context_registers_the_native_hook_and_fires_on_the_Menu_key()
    {
        using var tree = new PrismTree();
        var tv = new TreeView(tree, new[] { new TreeNode("one") });
        tree.Root = tv;
        tree.Layout(20, 5);
        tree.SetFocus(tv);
        var tvCalls = 0;
        Action<TreeView, int?, ushort, ushort> tvHandler = (_, _, _, _) => tvCalls++;
        Assert.False(tree.SendKey(Key.ContextMenu)); // no handler: the request is not taken
        tv.Context += tvHandler;
        Assert.True(tree.SendKey(Key.ContextMenu));
        Assert.Equal(1, tvCalls);
        tv.Context -= tvHandler; // last handler removed: the native hook goes
        Assert.False(tree.SendKey(Key.ContextMenu));
        Assert.Equal(1, tvCalls);

        var table = new TableView(tree, new[] { new Column("Name", 8) }, new[] { new[] { "a" } });
        tree.Root = table;
        tree.Layout(20, 5);
        tree.SetFocus(table);
        var tableCalls = 0;
        Action<TableView, int?, ushort, ushort> tableHandler = (_, _, _, _) => tableCalls++;
        Assert.False(tree.SendKey(Key.ContextMenu));
        table.Context += tableHandler;
        Assert.True(tree.SendKey(Key.ContextMenu));
        Assert.Equal(1, tableCalls);
        table.Context -= tableHandler;
        Assert.False(tree.SendKey(Key.ContextMenu));
        Assert.Equal(1, tableCalls);
    }

    // ---- 6. TableView row validation ---------------------------------------------------------------------

    [Fact]
    public void A_null_TableView_row_names_its_index_and_an_overlong_row_is_refused()
    {
        using var tree = new PrismTree();
        var cols = new[] { new Column("A", 4), new Column("B", 4) };

        var nullRow = Assert.Throws<ArgumentNullException>(() => new TableView(tree, cols, new[] { new[] { "a", "b" }, null! }));
        Assert.Contains("row 1", nullRow.Message);

        var extra = Assert.Throws<ArgumentException>(() => new TableView(tree, cols, new[] { new[] { "a", "b", "c" } }));
        Assert.Contains("row 0", extra.Message);

        _ = new TableView(tree, cols, new[] { new[] { "a" } }); // a SHORT row is still padded
    }
}
