using Prism;
using Prism.Controls;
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
        statusBlock.Bind(status);
        var save = new Button(tree, "Save");
        var delete = new Button(tree, "Delete");
        var wrap = new Checkbox(tree, "wrap text", false);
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
    public void Bind_only_accepts_a_StringSignal()
    {
        // A compile-time guarantee, not a runtime one: TextBlock.Bind's only overload takes a
        // StringSignal, so `textBlock.Bind(new BoolSignal(tree, false))` does not compile. Verified
        // here by reflection: exactly one Bind overload exists, and its parameter type is StringSignal.
        var bindMethods = typeof(TextBlock).GetMethods().Where(m => m.Name == nameof(TextBlock.Bind)).ToList();
        var bind = Assert.Single(bindMethods);
        Assert.Equal(typeof(StringSignal), bind.GetParameters()[0].ParameterType);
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
        built.Tree.SendKey('\r');

        Assert.True(deleteClicked);
        Assert.False(saveClicked);
    }

    [Fact]
    public void Semantic_with_cap_returns_at_least_as_many_bytes_as_without()
    {
        using var built = BuildBasicTreeDisposable();
        built.Tree.Layout(40, 6);

        const ushort secretCap = 42;
        built.StatusBlock.SetObserveCap(secretCap, tombstone: true);

        var withoutCap = built.Tree.Semantic();
        var withCap = built.Tree.Semantic(secretCap);

        Assert.NotEmpty(withCap);
        Assert.True(withCap.Length > withoutCap.Length,
            $"expected the viewer without the cap to see strictly fewer bytes ({withoutCap.Length} vs {withCap.Length})");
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
    public void Dispose_twice_is_safe_and_use_after_dispose_throws()
    {
        var built = BuildBasicTreeDisposable();
        built.Tree.Dispose();
        built.Tree.Dispose(); // must not throw

        Assert.Throws<ObjectDisposedException>(() => built.Tree.Layout(10, 2));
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
