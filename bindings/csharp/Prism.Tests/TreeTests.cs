using Prism;
using Prism.Controls;
using Prism.Native;
using Prism.Signals;

namespace Prism.Tests;

/// <summary>These xunit facts exercise the object model end to end. Every one of them is expected to
/// FAIL AT RUNTIME with a DllNotFoundException-shaped error until the sibling Zig lane's libprism_c.so
/// is built and PRISM_C_LIB (or a copy beside the test assembly) makes it loadable — see
/// bindings/csharp/test.sh. What must be green without the native lib is `dotnet build`.</summary>
public class TreeTests
{
    private static (PrismTree tree, StringSignal status, TextBlock statusBlock, Button save, Button delete, Checkbox wrap) BuildBasicTree()
    {
        var tree = new PrismTree();
        var status = new StringSignal(tree, "idle");
        var title = new TextBlock(tree, "prism csharp sample");
        var statusBlock = new TextBlock(tree, "");
        statusBlock.BindText(status);
        // Action-bearing controls need an automation id or the semantic wire withholds their verbs
        // (PRISM_SEM_FLAG_BAD_ID) — set on every one, per c-abi.md's id requirement.
        var save = new Button(tree, "Save") { Id = "save" };
        var delete = new Button(tree, "Delete") { Id = "delete" };
        var wrap = new Checkbox(tree, "wrap text", false) { Id = "wrap" };
        var stack = new StackPanel(tree, Orientation.Vertical, title, statusBlock, save, delete, wrap);
        var border = new Border(tree, stack);
        tree.Root = border;
        return (tree, status, statusBlock, save, delete, wrap);
    }

    [Fact]
    public void Layout_renders_bound_text_in_row_text()
    {
        using var built = BuildBasicTreeDisposable();
        built.Tree.Layout(40, 6);
        var text = built.Tree.Text();
        Assert.Contains("prism csharp sample", text);
        Assert.Contains("idle", text);
    }

    [Fact]
    public void Clicked_sets_signal_and_frame_reflects_it()
    {
        using var built = BuildBasicTreeDisposable();
        built.Tree.Layout(40, 6);

        built.Save.Clicked += _ => built.Status.Value = "saved";
        built.Save.Invoke(Verb.Invoke);
        built.Tree.Frame();

        var text = built.Tree.Text();
        Assert.Contains("saved", text);
    }

    [Fact]
    public void Cap_gated_action_denies_without_the_cap_and_missing_verb_is_not_found()
    {
        using var built = BuildBasicTreeDisposable();
        const ushort adminCap = 7;

        var fired = false;
        built.Delete.AddAction(Verb.Invoke, adminCap, _ => fired = true);

        var denied = Assert.Throws<PrismException>(() => built.Delete.Invoke(Verb.Invoke));
        Assert.Equal(PrismStatus.Denied, denied.Status);
        Assert.False(fired);

        // succeeds when the right cap is presented
        built.Delete.Invoke(Verb.Invoke, adminCap);
        Assert.True(fired);

        var notFound = Assert.Throws<PrismException>(() => built.Delete.Invoke(Verb.Toggle, adminCap));
        Assert.Equal(PrismStatus.NotFound, notFound.Status);
    }

    [Fact]
    public void StringSignal_Value_round_trips_empty_and_multibyte_text()
    {
        using var tree = new PrismTree();
        var sig = new StringSignal(tree, "h\u00e9llo \u4e16");
        Assert.Equal("h\u00e9llo \u4e16", sig.Value);
        sig.Value = "";
        Assert.Equal("", sig.Value);
    }

    [Fact]
    public void Bind_only_accepts_a_StringSignal()
    {
        // A compile-time guarantee, not a runtime one: TextBlock.BindText's only overload takes a
        // StringSignal, so `textBlock.BindText(new BoolSignal(tree, false))` does not compile. Verified
        // here by reflection: exactly one BindText overload exists, and its parameter type is StringSignal.
        var bindMethods = typeof(TextBlock).GetMethods().Where(m => m.Name == nameof(TextBlock.BindText)).ToList();
        var bind = Assert.Single(bindMethods);
        Assert.Equal(typeof(StringSignal), bind.GetParameters()[0].ParameterType);
    }

    [Fact]
    public void BindText_rejects_a_signal_from_a_different_tree()
    {
        // BUG-1 (01M1TAHM6C): the managed twin of the native cross-tree check.
        using var otherTree = new PrismTree();
        var otherSig = new StringSignal(otherTree, "x");
        using var tree = new PrismTree();
        var block = new TextBlock(tree, "");
        Assert.Throws<ArgumentException>(() => block.BindText(otherSig));
    }

    [Fact]
    public void Exception_inside_Clicked_surfaces_from_Invoke_not_a_crash()
    {
        using var built = BuildBasicTreeDisposable();
        var boom = new InvalidOperationException("boom from handler");
        built.Save.Clicked += _ => throw boom;

        var thrown = Assert.Throws<InvalidOperationException>(() => built.Save.Invoke(Verb.Invoke));
        Assert.Same(boom, thrown);
    }

    [Fact]
    public void Tab_then_enter_fires_the_second_focused_buttons_click()
    {
        using var built = BuildBasicTreeDisposable();
        built.Tree.Layout(40, 6);
        built.Tree.SetFocus(built.Save, built.Delete);

        var saveClicked = false;
        var deleteClicked = false;
        built.Save.Clicked += _ => saveClicked = true;
        built.Delete.Clicked += _ => deleteClicked = true;

        built.Tree.SendKey(Key.Tab);
        built.Tree.SendKey(Key.Enter);

        Assert.True(deleteClicked);
        Assert.False(saveClicked);
    }

    [Fact]
    public void Semantic_with_cap_returns_more_bytes_and_ids_avoid_bad_id_flag()
    {
        using var built = BuildBasicTreeDisposable();
        built.Tree.Layout(40, 6);

        const ushort secretCap = 42;
        built.StatusBlock.SetObserveCap(secretCap, tombstone: true);

        var withoutCap = built.Tree.Semantic();
        var withCap = built.Tree.Semantic(secretCap);

        Assert.NotEmpty(withCap.Bytes);
        Assert.True(withCap.Bytes.Length > withoutCap.Bytes.Length,
            $"expected the viewer without the cap to see strictly fewer bytes ({withoutCap.Bytes.Length} vs {withCap.Bytes.Length})");

        // Save/Delete/Wrap all carry an automation id (BuildBasicTree), so neither viewer should see
        // PRISM_SEM_FLAG_BAD_ID (item 13: app_tree.zig itself omits ids — this fixture deliberately does not).
        Assert.False(withoutCap.Flags.HasFlag(SemanticFlags.BadId));
        Assert.False(withCap.Flags.HasFlag(SemanticFlags.BadId));

        // The stream names its own layout in-band (byte 1); this binding's constant must match the library.
        Assert.Equal(Limits.SemanticWireVersion, withCap.WireVersion);
        Assert.Equal((byte)(0x80 | Limits.SemanticWireVersion), withCap.Bytes[1]);
    }

    [Fact]
    public void PrismRunOptions_is_64_bytes_on_64_bit()
    {
        if (nint.Size != 8) return; // the header's documented layout is stated for x86-64
        unsafe
        {
            Assert.Equal(64, sizeof(PrismRunOptions));
        }
    }

    [Fact]
    public void AddAction_with_no_handler_is_a_discoverable_cap_gated_action()
    {
        using var built = BuildBasicTreeDisposable();
        const ushort auditCap = 99;
        built.Delete.AddAction(Verb.SetValue, auditCap); // no handler: prism_c.h's fn MAY be NULL

        var denied = Assert.Throws<PrismException>(() => built.Delete.Invoke(Verb.SetValue));
        Assert.Equal(PrismStatus.Denied, denied.Status);

        // presenting the cap succeeds even though nothing is wired up to handle it
        built.Delete.Invoke(Verb.SetValue, auditCap);
    }

    [Fact]
    public void Reregistering_a_checkboxs_builtin_toggle_verb_is_rejected()
    {
        using var built = BuildBasicTreeDisposable();
        var ex = Assert.Throws<PrismException>(() => built.Wrap.AddAction(Verb.Toggle, Cap.Public, _ => { }));
        Assert.Equal(PrismStatus.Arg, ex.Status);
    }

    [Fact]
    public void Frame_reports_whether_anything_painted()
    {
        using var built = BuildBasicTreeDisposable();
        built.Tree.Layout(40, 6);
        built.Status.Value = "changed";
        var painted = built.Tree.Frame();
        Assert.True(painted);
    }

    [Fact]
    public void RequestQuit_throws_State_when_not_running()
    {
        using var built = BuildBasicTreeDisposable();
        var ex = Assert.Throws<PrismException>(() => built.Tree.RequestQuit());
        Assert.Equal(PrismStatus.State, ex.Status);
    }

    [Fact]
    public void Cross_thread_use_throws_InvalidOperationException()
    {
        using var built = BuildBasicTreeDisposable();

        Exception? caught = null;
        var thread = new Thread(() =>
        {
            try
            {
                built.Tree.Layout(10, 2);
            }
            catch (Exception ex)
            {
                caught = ex;
            }
        });
        thread.Start();
        thread.Join();

        Assert.IsType<InvalidOperationException>(caught);
    }

    [Fact]
    public void Constructing_a_control_from_a_second_thread_throws_InvalidOperationException()
    {
        // RISK (01M1T5HZV): every Control ctor's Create() factory checks the thread itself (and
        // Control's own base ctor checks again, defense in depth) -- fixed in Control.cs's constructor.
        using var tree = new PrismTree();

        Exception? caught = null;
        var thread = new Thread(() =>
        {
            try
            {
                _ = new Prism.Controls.TextBlock(tree, "off-thread");
            }
            catch (Exception ex)
            {
                caught = ex;
            }
        });
        thread.Start();
        thread.Join();

        Assert.IsType<InvalidOperationException>(caught);
    }

    [Fact]
    public void Overlay_push_composites_over_the_base_tree_and_pop_restores_it()
    {
        using var built = BuildBasicTreeDisposable();
        built.Tree.Layout(40, 6);
        Assert.Contains("prism csharp sample", built.Tree.Text());

        var popup = new TextBlock(built.Tree, "POPUP-TEXT");
        Assert.True(built.Tree.OverlayIsEmpty());
        Assert.Null(built.Tree.OverlayTop());
        built.Tree.PushOverlay(popup, 0, 0, 11, 1);
        Assert.False(built.Tree.OverlayIsEmpty());

        // The push alone (base tree otherwise clean) still forces a repaint, or the popup would never
        // reach the surface — the same "overlay_dirty forces invalidateAll" mechanism the Zig-side test
        // (cabi_test.zig) exercises directly.
        Assert.True(built.Tree.Frame());
        Assert.Contains("POPUP-TEXT", built.Tree.Text());
        Assert.Same(popup, built.Tree.OverlayTop());
        Assert.Same(popup, built.Tree.HitTestOverlay(0, 0));
        Assert.Null(built.Tree.HitTestOverlay(39, 5)); // far outside the pushed rect

        built.Tree.PopOverlay();
        Assert.True(built.Tree.OverlayIsEmpty());
        Assert.True(built.Tree.Frame()); // popping ALSO forces a repaint (erases the stale overlay pixels)
        Assert.DoesNotContain("POPUP-TEXT", built.Tree.Text());
    }

    [Fact]
    public void Overlay_pop_on_an_empty_stack_throws_State_and_a_push_beyond_MaxOverlays_throws_Full()
    {
        using var built = BuildBasicTreeDisposable();
        var empty = Assert.Throws<PrismException>(() => built.Tree.PopOverlay());
        Assert.Equal(PrismStatus.State, empty.Status);

        for (var i = 0; i < NativeMethods.MaxOverlays; i++)
        {
            built.Tree.PushOverlay(new TextBlock(built.Tree, "x"), 0, 0, 1, 1);
        }
        var full = Assert.Throws<PrismException>(() => built.Tree.PushOverlay(new TextBlock(built.Tree, "y"), 0, 0, 1, 1));
        Assert.Equal(PrismStatus.Full, full.Status);
    }

    [Fact]
    public void Dispose_twice_is_safe_and_use_after_dispose_throws()
    {
        var built = BuildBasicTreeDisposable();
        built.Tree.Dispose();
        built.Tree.Dispose(); // must not throw

        Assert.Throws<ObjectDisposedException>(() => built.Tree.Layout(10, 2));
    }

    [Fact]
    public void A_control_member_after_Dispose_throws_ObjectDisposedException_not_a_dangling_native_call()
    {
        // R1 (01M1TAHM6C): a Control's own members used to call ONLY Tree.CheckThread(), never
        // Tree.ThrowIfDisposed() -- so a Control member invoked after Dispose() sailed past the (still
        // same-thread) CheckThread straight into a native call carrying a dangling tree handle. Fixed by
        // folding the disposed-check into CheckThread itself, so every Control member (not just
        // PrismTree's own methods) is covered.
        var built = BuildBasicTreeDisposable();
        built.Tree.Dispose();

        Assert.Throws<ObjectDisposedException>(() => built.Save.Name = "x");
        Assert.Throws<ObjectDisposedException>(() => built.StatusBlock.Text = "y");
    }

    private static BasicTree BuildBasicTreeDisposable()
    {
        var (tree, status, statusBlock, save, delete, wrap) = BuildBasicTree();
        return new BasicTree(tree, status, statusBlock, save, delete, wrap);
    }

    private sealed class BasicTree : IDisposable
    {
        public PrismTree Tree { get; }
        public StringSignal Status { get; }
        public TextBlock StatusBlock { get; }
        public Button Save { get; }
        public Button Delete { get; }
        public Checkbox Wrap { get; }

        public BasicTree(PrismTree tree, StringSignal status, TextBlock statusBlock, Button save, Button delete, Checkbox wrap)
        {
            Tree = tree;
            Status = status;
            StatusBlock = statusBlock;
            Save = save;
            Delete = delete;
            Wrap = wrap;
        }

        public void Dispose() => Tree.Dispose();
    }
}
