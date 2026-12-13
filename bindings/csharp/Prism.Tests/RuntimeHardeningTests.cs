using Prism;
using Prism.Controls;
using Prism.Native;
using Prism.Signals;

namespace Prism.Tests;

/// <summary>01M970B8A: the C# runtime's edges -- run options, the held-button mask, pixel-buffer lifetime,
/// signal construction, the loader, and the candidate sink.</summary>
public class RuntimeHardeningTests
{
    // ---- 1. QuitKeys: empty is an override, null is the default ------------------------------------------

    [Fact]
    public unsafe void RunOptions_empty_QuitKeys_is_a_non_null_pointer_with_length_zero_and_null_is_null()
    {
        Span<byte> anchor = stackalloc byte[1];
        var empty = new RunOptions { QuitKeys = Array.Empty<byte>() }.ToNative(anchor, null, 0, null, 0);
        Assert.True(empty.QuitKeysPtr != null);
        Assert.Equal((nuint)0, empty.QuitKeysLen);

        var unset = new RunOptions().ToNative(anchor, null, 0, null, 0);
        Assert.True(unset.QuitKeysPtr == null);
        Assert.Equal((nuint)0, unset.QuitKeysLen);

        var keys = new byte[] { 0x03, 0x11 };
        fixed (byte* k = keys)
        {
            var some = new RunOptions { QuitKeys = keys }.ToNative(anchor, null, 0, k, 0);
            Assert.True(some.QuitKeysPtr == k);
            Assert.Equal((nuint)2, some.QuitKeysLen);
        }
    }

    [Fact]
    public unsafe void RunOptions_ToNative_copies_every_field()
    {
        Span<byte> anchor = stackalloc byte[1];
        var o = new RunOptions { Mode = RunMode.Native, Width = 80, Height = 24, RawArrows = true }.ToNative(anchor, null, 5, null, 7);
        Assert.Equal((uint)sizeof(PrismRunOptions), o.StructSize);
        Assert.Equal((byte)RunMode.Native, o.Mode);
        Assert.Equal((ushort)80, o.Width);
        Assert.Equal((ushort)24, o.Height);
        Assert.Equal((byte)1, o.RawArrows);
        Assert.Equal((nuint)5, o.TitleLen);
        Assert.Equal((nint)7, o.TickUser);
        Assert.True(o.OnTick == null);
    }

    // ---- 2. the held-button mask survives a throwing handler ---------------------------------------------

    private static (PrismTree tree, Slider slider) BuildSlider()
    {
        var tree = new PrismTree();
        var slider = new Slider(tree, 0f, 100f, 1f, 0f);
        tree.Root = new StackPanel(tree, Orientation.Vertical, new TextBlock(tree, "label"), slider);
        tree.LayoutPixels(240, 120, PrismTheme.Native);
        return (tree, slider);
    }

    [Fact]
    public void A_Down_whose_handler_throws_still_tracks_the_held_button()
    {
        var (tree, slider) = BuildSlider();
        using (tree)
        {
            var r = slider.Rect;
            int cx = r.X + r.Width / 2, cy = r.Y + r.Height / 2;
            bool first = true;
            slider.Changed += (_, _) =>
            {
                if (!first) return;
                first = false;
                throw new InvalidOperationException("boom");
            };

            Assert.Throws<InvalidOperationException>(() => tree.PointerEvent(PrismPointerKind.Down, cx, cy));
            Assert.Equal(PrismButtons.Primary, tree.HeldButtons);

            // The next default-args Move sends buttons = Primary: a drag, not a missed up.
            Assert.True(tree.PointerEvent(PrismPointerKind.Move, 5000, cy).Captured);
            Assert.Equal(PrismButtons.Primary, tree.HeldButtons);
        }
    }

    // ---- one gesture, one pointer path -------------------------------------------------------------------

    [Fact]
    public void A_legacy_PointerDown_or_PointerMove_while_a_stream_button_is_held_throws_but_a_click_does_not_poison_the_stream()
    {
        var (tree, slider) = BuildSlider();
        using (tree)
        {
            var r = slider.Rect;
            int cx = r.X + r.Width / 2, cy = r.Y + r.Height / 2;

            tree.PointerEvent(PrismPointerKind.Down, cx, cy);
            Assert.Throws<InvalidOperationException>(() => tree.PointerMove((ushort)cx, (ushort)cy));
            Assert.Throws<InvalidOperationException>(() => tree.PointerDown((ushort)cx, (ushort)cy));
            tree.PointerEvent(PrismPointerKind.Up, cx, cy);
            tree.PointerMove((ushort)cx, (ushort)cy); // the gesture ended: the old pair is usable again

            // PointerDown is a complete click with no end event: the stream after it is not a mix.
            tree.PointerDown((ushort)cx, (ushort)cy);
            tree.PointerEvent(PrismPointerKind.Move, cx, cy);
            tree.PointerEvent(PrismPointerKind.Up, cx, cy);
        }
    }

    // ---- 3. signals check the thread and the tree --------------------------------------------------------

    [Fact]
    public void Signal_constructors_throw_from_a_second_thread_and_after_Dispose()
    {
        var tree = new PrismTree();
        var makers = new Func<PrismTree, object>[]
        {
            t => new ByteSignal(t, 0),
            t => new UIntSignal(t, 0),
            t => new FloatSignal(t, 0f),
            t => new StringSignal(t, "x"),
        };

        foreach (var make in makers)
        {
            Exception? caught = null;
            var thread = new Thread(() =>
            {
                try { make(tree); } catch (Exception ex) { caught = ex; }
            });
            thread.Start();
            thread.Join();
            Assert.IsType<InvalidOperationException>(caught);
        }

        tree.Dispose();
        foreach (var make in makers)
        {
            Assert.Throws<ObjectDisposedException>(() => make(tree));
        }
    }

    // ---- 4/5. the loader ---------------------------------------------------------------------------------

    [Fact]
    public void A_set_but_bad_PRISM_C_LIB_throws_DllNotFoundException_naming_it()
    {
        var ex = Assert.Throws<DllNotFoundException>(() => NativeMethods.LoadFromEnvPath("/nonexistent/libprism_c.so"));
        Assert.Contains("/nonexistent/libprism_c.so", ex.Message);

        var junk = Path.GetTempFileName(); // exists, is not a library
        try
        {
            var ex2 = Assert.Throws<DllNotFoundException>(() => NativeMethods.LoadFromEnvPath(junk));
            Assert.Contains(junk, ex2.Message);
        }
        finally
        {
            File.Delete(junk);
        }

        Assert.Equal((nint)0, NativeMethods.LoadFromEnvPath(null));
        Assert.Equal((nint)0, NativeMethods.LoadFromEnvPath(""));
    }

    [Fact]
    public void An_ABI_major_mismatch_is_a_PrismAbiException_and_the_loaded_library_passes_the_check()
    {
        var ex = Assert.Throws<PrismAbiException>(() => NativeMethods.CheckAbi((NativeMethods.AbiMajor - 1) << 16));
        Assert.Equal(NativeMethods.AbiMajor - 1, ex.ActualMajor);
        NativeMethods.EnsureLoaded(); // the real library is the right major
    }

    // ---- 6. a failed strsink push surfaces ---------------------------------------------------------------

    [Fact]
    public unsafe void A_failing_candidate_push_surfaces_from_the_calling_API()
    {
        using var tree = new PrismTree();
        var repl = new Repl(tree);
        repl.OnCandidates = _ => new[] { "alpha" };
        tree.Root = repl;
        tree.Layout(40, 8);

        // A NULL sink makes prism_strsink_push fail: the trampoline returns 0 (discard) and parks the error.
        var fn = Trampolines.CandidatesFn;
        nint user;
        PrismException.ThrowIfError(NativeMethods.prism_control_get_user(repl.Handle, &user));
        byte keep = fn(repl.Handle, null, 0, 0, user);
        Assert.Equal(0, keep);
        // Frame rethrows a parked exception (Repl.SendKey does not yet: the generated setters are 01M970B8N).
        var ex = Assert.Throws<PrismException>(() => tree.Frame());
        Assert.True(ex.RawCode < 0);
    }

    // ---- 7. a PixelBuffer is checked against the tree's pixel layout -------------------------------------

    [Fact]
    public void A_PixelBuffer_throws_after_LayoutPixels_and_after_Dispose()
    {
        var tree = new PrismTree();
        tree.Root = new TextBlock(tree, "pixels");
        tree.LayoutPixels(120, 40, PrismTheme.Native);
        tree.FramePixels();

        var live = tree.Pixels();
        Assert.Equal(live.Stride * live.Height, live.AsSpan().Length); // valid while current
        Assert.Equal(live.Width, live.Row(0).Length);
        Assert.NotEqual((nint)0, live.Data);

        tree.LayoutPixels(160, 60, PrismTheme.Native); // may reallocate: `live` is stale
        AssertStale(live);

        var fresh = tree.Pixels();
        Assert.Equal(fresh.Stride * fresh.Height, fresh.AsSpan().Length);
        tree.Dispose();
        AssertStale(fresh);
    }

    private static void AssertStale(PixelBuffer b)
    {
        // A ref struct cannot be captured by a lambda, so each member is probed inline.
        bool span = false, row = false, data = false;
        try { _ = b.AsSpan().Length; } catch (InvalidOperationException) { span = true; }
        try { _ = b.Row(0).Length; } catch (InvalidOperationException) { row = true; }
        try { _ = b.Data; } catch (InvalidOperationException) { data = true; }
        Assert.True(span, "AsSpan");
        Assert.True(row, "Row");
        Assert.True(data, "Data");
    }
}
