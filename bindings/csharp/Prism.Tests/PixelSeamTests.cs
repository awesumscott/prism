using Prism;
using Prism.Controls;

namespace Prism.Tests;

/// <summary>The host-embed pixel seam (c-abi.md §9c) exercised from the managed side — the same three
/// contracts the Zig host-unit tests pin, driven through the binding a WinForms/WPF/Avalonia host would
/// actually use: a host-owned surface receives the pixels prism drew, a resize is reflected, and a
/// pointer routed from the host reaches the right control.
///
/// <para>These are HEADLESS: they never open a window. What a real desktop host adds on top is the blit
/// itself (<c>WriteableBitmap.WritePixels(rect, buffer.Data, bytes, stride)</c>) and the wiring of its
/// own resize/paint/mouse events to LayoutPixels/FramePixels/PointerDown. That last mile is unverified
/// on this Linux CI box — no WinForms/WPF window can be created here — and is called out as such in
/// CHANGELOG.md; everything BELOW the blit is covered here and in cabi_test.zig.</para></summary>
public class PixelSeamTests
{
    private static (PrismTree tree, Button alpha, Button bravo) BuildPixelTree()
    {
        var tree = new PrismTree();
        var alpha = new Button(tree, "Alpha") { Id = "alpha" };
        var bravo = new Button(tree, "Bravo") { Id = "bravo" };
        var stack = new StackPanel(tree, Orientation.Vertical, alpha, bravo);
        tree.Root = stack;
        return (tree, alpha, bravo);
    }

    /// <summary>Does any pixel of <paramref name="r"/> differ from <paramref name="bg"/>?</summary>
    private static bool AnyInk(PixelBuffer buf, Rect r, uint bg)
    {
        for (int y = r.Y; y < r.Y + r.Height; y++)
        {
            var row = buf.Row(y);
            for (int x = r.X; x < r.X + r.Width; x++)
            {
                if (row[x] != bg) return true;
            }
        }

        return false;
    }

    [Fact]
    public void Host_owned_surface_receives_the_pixels_prism_drew()
    {
        var (tree, alpha, _) = BuildPixelTree();
        using (tree)
        {
            // Nothing painted yet: the borrow is refused rather than handing back a stale pointer.
            // (A statement lambda, not an expression one: PixelBuffer is a ref struct and so cannot be
            // a generic type argument — which is exactly the property that keeps a borrow from being
            // stashed in a field that outlives it.)
            var early = Assert.Throws<PrismException>(() => { tree.Pixels(); });
            Assert.Equal(PrismStatus.State, early.Status);

            tree.LayoutPixels(240, 120, PrismTheme.Native);
            var buf = tree.Pixels();
            Assert.Equal(240, buf.Width);
            Assert.Equal(120, buf.Height);
            Assert.Equal(240, buf.Stride);
            Assert.NotEqual(0, buf.Data);
            Assert.Equal(240 * 120, buf.AsSpan().Length);

            // The bottom row is untouched background; the button's own rect is not. The pair is the
            // point: either half alone passes on a buffer of noise or on a buffer of nothing.
            uint bg = buf.Row(buf.Height - 1)[0];
            Assert.False(AnyInk(buf, new Rect(0, (ushort)(buf.Height - 1), (ushort)buf.Width, 1), bg));
            Assert.True(AnyInk(buf, alpha.Rect, bg));
        }
    }

    [Fact]
    public void Theme_selects_the_painted_background()
    {
        var (tree, _, _) = BuildPixelTree();
        using (tree)
        {
            tree.LayoutPixels(160, 80, PrismTheme.Default);
            uint dark = tree.Pixels().Row(79)[0];

            tree.LayoutPixels(160, 80, PrismTheme.Light);
            uint bright = tree.Pixels().Row(79)[0];

            // A seam that ignored its theme argument would paint the same field twice.
            Assert.NotEqual(dark, bright);
        }
    }

    [Fact]
    public void Resize_is_reflected_in_the_buffer_the_stride_and_the_geometry()
    {
        var (tree, alpha, _) = BuildPixelTree();
        using (tree)
        {
            tree.LayoutPixels(200, 80, PrismTheme.Native);
            var small = tree.Pixels();
            Assert.Equal(200, small.Width);
            Assert.Equal(80, small.Height);
            Assert.Equal(200, small.Stride);
            Assert.Equal(200, (int)tree.Root!.Rect.Width);

            tree.LayoutPixels(320, 140, PrismTheme.Native);
            var big = tree.Pixels();
            Assert.Equal(320, big.Width);
            Assert.Equal(140, big.Height);
            Assert.Equal(320, big.Stride);
            Assert.Equal(320, (int)tree.Root!.Rect.Width);
            Assert.Equal(140, (int)tree.Root!.Rect.Height);

            // The far corner of the GROWN buffer is real, addressable memory — a resize that forgot to
            // reallocate would index past a 200×80 allocation here — and the content was REPAINTED at
            // the new size, not merely reallocated.
            uint bg = big.Row(big.Height - 1)[big.Width - 1];
            Assert.True(AnyInk(big, alpha.Rect, bg));

            // …and back down: the reallocation path runs in both directions.
            tree.LayoutPixels(120, 48, PrismTheme.Native);
            Assert.Equal(120, tree.Pixels().Width);
            Assert.Equal(48, tree.Pixels().Height);
        }
    }

    [Fact]
    public void Pointer_routed_from_the_host_reaches_the_right_control()
    {
        var (tree, alpha, bravo) = BuildPixelTree();
        using (tree)
        {
            int alphaHits = 0, bravoHits = 0;
            alpha.Clicked += _ => alphaHits++;
            bravo.Clicked += _ => bravoHits++;

            tree.LayoutPixels(240, 160, PrismTheme.Native);
            var ra = alpha.Rect;
            var rb = bravo.Rect;
            Assert.NotEqual(ra.Y, rb.Y); // two distinct places to aim at

            var hitA = tree.PointerDown((ushort)(ra.X + ra.Width / 2), (ushort)(ra.Y + ra.Height / 2));
            Assert.Same(alpha, hitA);
            Assert.Equal(1, alphaHits);
            Assert.Equal(0, bravoHits);

            var hitB = tree.PointerDown((ushort)(rb.X + rb.Width / 2), (ushort)(rb.Y + rb.Height / 2));
            Assert.Same(bravo, hitB);
            Assert.Equal(1, alphaHits);
            Assert.Equal(1, bravoHits);

            // A point past the surface misses everything.
            Assert.Null(tree.PointerDown(60000, 60000));
            Assert.Equal(1, alphaHits);
            Assert.Equal(1, bravoHits);
        }
    }

    [Fact]
    public void Host_click_is_cap_checked_like_an_agents_verb()
    {
        var (tree, alpha, _) = BuildPixelTree();
        using (tree)
        {
            const ushort adminCap = 7;
            bool fired = false;
            alpha.AddAction(Verb.Invoke, adminCap, _ => fired = true);

            tree.LayoutPixels(200, 120, PrismTheme.Native);
            var r = alpha.Rect;
            ushort cx = (ushort)(r.X + r.Width / 2);
            ushort cy = (ushort)(r.Y + r.Height / 2);

            // The hit is reported, the handler is not run: a click is enforcement, not just discovery.
            Assert.Same(alpha, tree.PointerDown(cx, cy));
            Assert.False(fired);

            Assert.Same(alpha, tree.PointerDown(cx, cy, adminCap));
            Assert.True(fired);
        }
    }

    [Fact]
    public void FramePixels_skips_an_idle_tree_and_repaints_a_changed_one()
    {
        var tree = new PrismTree();
        using (tree)
        {
            var status = new Prism.Signals.StringSignal(tree, "idle");
            var block = new TextBlock(tree, "");
            block.BindText(status);
            tree.Root = new StackPanel(tree, Orientation.Vertical, block);

            var early = Assert.Throws<PrismException>(() => tree.FramePixels());
            Assert.Equal(PrismStatus.State, early.Status);

            tree.LayoutPixels(200, 60, PrismTheme.Native);
            Assert.False(tree.FramePixels()); // clean tree: nothing to blit

            status.Value = "a much longer status line";
            Assert.True(tree.FramePixels()); // a real change repaints, in place
        }
    }
}
