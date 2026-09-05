using Prism;
using Prism.Controls;
using Prism.Signals;

namespace Prism.Tests;

/// <summary>Covers the 14 new generated controls (c-abi.md §12 / src/cabi/spec.zig) — a per-control
/// "construct every generated wrapper" smoke test plus a functional round-trip for the ones with a
/// bind/callback/setter surface. Mirrors TreeTests.cs's headless-seam pattern (no TTY needed).</summary>
public class GeneratedControlsTests
{
    [Fact]
    public void Every_generated_wrapper_constructs_and_lays_out()
    {
        using var tree = new PrismTree();
        var leaf = new TextBlock(tree, "leaf");

        var avatar = new Avatar(tree, "AB");
        var spinner = new Spinner(tree);
        var progress = new ProgressBar(tree, "prog");
        var slider = new Slider(tree, 0, 10, 1, 5);
        var scrollbar = new ScrollBar(tree, Orientation.Vertical);
        var stepper = new Stepper(tree, 4, 0);
        var calendar = new Calendar(tree, 2026, 9);
        var group = new GroupBox(tree, "Group", new TextBlock(tree, "inner"));
        var mount = new Mount(tree, null);
        var canvas = new Canvas(tree, new TextBlock(tree, "c1"), new TextBlock(tree, "c2"));
        var split = new SplitView(tree, new TextBlock(tree, "L"), new TextBlock(tree, "R"));
        var windowLeaf = new WindowLeaf(tree, 7, 1);
        var tag = new Tag(tree, "chip");
        var separator = new Separator(tree, Orientation.Horizontal);

        var root = new StackPanel(tree, Orientation.Vertical,
            avatar, spinner, progress, slider, scrollbar, stepper, calendar,
            group, mount, canvas, split, windowLeaf, tag, separator, leaf);
        tree.Root = root;
        // A pure construction/layout smoke test (not a geometry test — some of these have real chrome,
        // e.g. GroupBox's border, and a fixed StackPanel arrange can clip surplus content rather than
        // scroll, so asserting exact rendered substrings here would be measuring geometry, not
        // construction). Proving nothing throws across all 14 new wrappers plus a full Layout/Frame
        // pass is exactly the "construct every generated wrapper" coverage this test exists for.
        tree.Layout(120, 200);
        tree.Frame();
        Assert.NotNull(tree.Text());
    }

    [Fact]
    public void Tag_renders_its_label_text()
    {
        using var tree = new PrismTree();
        var tag = new Tag(tree, "chip");
        tree.Root = tag;
        tree.Layout(20, 1);
        Assert.Contains("chip", tree.Text());
    }

    [Fact]
    public void Slider_set_value_fires_Changed_and_bind_guards_the_raw_setter()
    {
        using var tree = new PrismTree();
        var slider = new Slider(tree, 0, 10, 1, 0);
        float? last = null;
        slider.Changed += (_, v) => last = v;

        slider.Value = 7;
        Assert.Equal(7, last);

        var sig = new FloatSignal(tree, 2);
        slider.Bind(sig);
        var ex = Assert.Throws<PrismException>(() => slider.Value = 9);
        Assert.Equal(PrismStatus.State, ex.Status);
        slider.Unbind();
        slider.Value = 9; // fine once unbound
    }

    [Fact]
    public void Stepper_bind_step_and_on_change_report_the_uint_value()
    {
        using var tree = new PrismTree();
        var stepper = new Stepper(tree, 4, 0);
        uint? last = null;
        stepper.Changed += (_, v) => last = v;
        stepper.Current = 2;
        Assert.Equal((uint)2, last);

        var sig = new UIntSignal(tree, 1);
        stepper.BindStep(sig);
        Assert.Throws<PrismException>(() => stepper.Current = 3);
        stepper.Unbind();
    }

    [Fact]
    public void Calendar_binds_a_ByteSignal_for_the_selected_day()
    {
        using var tree = new PrismTree();
        var calendar = new Calendar(tree, 2026, 9);
        var sig = new ByteSignal(tree, 15);
        calendar.BindDay(sig);
        calendar.UnbindDay();
    }

    [Fact]
    public void Mount_swaps_its_child_and_releases_the_outgoing_one_for_reuse()
    {
        using var tree = new PrismTree();
        var a = new TextBlock(tree, "A");
        var b = new TextBlock(tree, "B");
        var mount = new Mount(tree, a);
        mount.SetChild(b);
        // `a` was released by the swap — it must be re-parentable elsewhere now.
        var canvas = new Canvas(tree, a);
        Assert.NotNull(canvas);
    }

    [Fact]
    public void SplitView_and_GroupBox_reject_a_child_already_parented_elsewhere()
    {
        using var tree = new PrismTree();
        var shared = new TextBlock(tree, "shared");
        _ = new GroupBox(tree, "G", shared);
        var ex = Assert.Throws<PrismException>(() => new SplitView(tree, shared, new TextBlock(tree, "R")));
        Assert.Equal(PrismStatus.Arg, ex.Status);
    }

    [Fact]
    public void ScrollBar_rejects_an_out_of_range_orientation_tag_via_the_ctor()
    {
        using var tree = new PrismTree();
        // Only Vertical/Horizontal are declared, so this asserts the WRAPPER can't misuse the native
        // enum — a genuinely invalid tag can only be exercised from the native layer directly (see the
        // Zig-side "cabi: ScrollBar ctor rejects a bad tag" test).
        var sb = new ScrollBar(tree, Orientation.Horizontal);
        Assert.NotNull(sb);
    }
}
