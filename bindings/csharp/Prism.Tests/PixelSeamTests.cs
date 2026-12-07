using Prism;
using Prism.Controls;
using Prism.Native;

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

    // ── the pointer half that is not a click, and a caller's own theme (c-abi.md §9d) ──────────────
    // Still headless, and the blit is still the unobserved last mile: nothing below opens a window
    // either, so a real host's WM_MOUSEMOVE coordinates reaching PointerMove is reasoned, not seen.

    /// <summary>Hover over Alpha, repaint, and report whether any pixel changed, at <paramref name="hoverMix"/>.</summary>
    private static bool HoverRepaintDiffers(byte hoverMix)
    {
        var (tree, alpha, _) = BuildPixelTree();
        using (tree)
        {
            tree.LayoutPixels(240, 160, new PixelOptions { Metrics = new PixelMetrics { HoverMix = hoverMix } });
            uint[] before = tree.Pixels().AsSpan().ToArray();
            var ra = alpha.Rect;
            tree.PointerMove((ushort)(ra.X + ra.Width / 2), (ushort)(ra.Y + ra.Height / 2), out bool changed);
            Assert.True(changed);
            Assert.True(tree.FramePixels());
            return !tree.Pixels().AsSpan().SequenceEqual(before);
        }
    }

    [Fact]
    public void PixelMetrics_HoverMix_reaches_the_paint_nonzero_tints_a_hovered_Button_and_0_repaints_the_same_pixels()
    {
        Assert.Equal((byte)64, new PixelMetrics().HoverMix);
        Assert.True(HoverRepaintDiffers(64));
        Assert.False(HoverRepaintDiffers(0));
    }

    [Fact]
    public void Pointer_move_reports_a_transition_only_when_the_hovered_control_changes()
    {
        var (tree, alpha, bravo) = BuildPixelTree();
        using (tree)
        {
            // Before any layout there is nothing arranged to hit-test.
            var early = Assert.Throws<PrismException>(() => tree.PointerMove(1, 1, out _));
            Assert.Equal(PrismStatus.State, early.Status);

            tree.LayoutPixels(240, 160, PrismTheme.Native);
            var ra = alpha.Rect;
            var rb = bravo.Rect;
            Assert.NotEqual(ra.Y, rb.Y);

            var hit = tree.PointerMove((ushort)(ra.X + ra.Width / 2), (ushort)(ra.Y + ra.Height / 2), out bool changed);
            Assert.Same(alpha, hit);
            Assert.True(changed);

            // A second move WITHIN the same control is not a transition — the flag a host branches its
            // repaint on, and the reason a move stream is cheap.
            hit = tree.PointerMove((ushort)(ra.X + ra.Width / 2 + 1), (ushort)(ra.Y + ra.Height / 2), out changed);
            Assert.Same(alpha, hit);
            Assert.False(changed);

            hit = tree.PointerMove((ushort)(rb.X + rb.Width / 2), (ushort)(rb.Y + rb.Height / 2), out changed);
            Assert.Same(bravo, hit);
            Assert.True(changed);

            // Off the tree: a transition to nothing, then no further transitions out there.
            Assert.Null(tree.PointerMove(60000, 60000, out changed));
            Assert.True(changed);
            Assert.Null(tree.PointerMove(60001, 60001, out changed));
            Assert.False(changed);
        }
    }

    [Fact]
    public void Pointer_move_dirties_the_surface_on_a_transition_and_invokes_nothing()
    {
        var (tree, alpha, _) = BuildPixelTree();
        using (tree)
        {
            int clicks = 0;
            alpha.Clicked += _ => clicks++;

            tree.LayoutPixels(240, 160, PrismTheme.Native);
            Assert.False(tree.FramePixels()); // settle

            var r = alpha.Rect;
            ushort cx = (ushort)(r.X + r.Width / 2);
            ushort cy = (ushort)(r.Y + r.Height / 2);

            tree.PointerMove(cx, cy, out bool changed);
            Assert.True(changed);
            Assert.True(tree.FramePixels()); // the transition really marked something dirty

            tree.PointerMove((ushort)(cx + 1), cy, out changed);
            Assert.False(changed);
            Assert.False(tree.FramePixels()); // …and a non-transition really did not

            // Hovering, however often, invokes nothing; the same coordinate CLICKED does. Without the
            // second half, "0 clicks" would also hold for a coordinate that never hit the button.
            for (int i = 0; i < 4; i++)
            {
                tree.PointerMove(cx, cy);
                tree.PointerMove(60000, 60000);
            }

            Assert.Equal(0, clicks);
            Assert.Same(alpha, tree.PointerDown(cx, cy));
            Assert.Equal(1, clicks);
        }
    }

    [Fact]
    public void Caller_supplied_palette_and_metrics_reach_the_surface()
    {
        var (tree, alpha, _) = BuildPixelTree();
        using (tree)
        {
            // Baseline through the options form with no overrides — identical to the preset call.
            tree.LayoutPixels(200, 80, new PixelOptions { Theme = PrismTheme.Native });
            uint presetBg = tree.Pixels().Row(79)[0];
            ushort presetH = alpha.Rect.Height;

            // A palette of the host's own: 0x00123456 is in no preset, so a seam ignoring Colors cannot
            // produce it by accident.
            const uint mine = 0x00123456;
            tree.LayoutPixels(200, 80, new PixelOptions
            {
                Theme = PrismTheme.Native,
                Colors = [mine, 0x00FFEE00, 0x00FF00FF, 0x00FF0000, 0x0000FFFF, 0x00888888, 0x00CCCCCC, 0x00222222],
            });
            Assert.Equal(mine, tree.Pixels().Row(79)[0]);
            Assert.NotEqual(mine, presetBg);

            // …and it is per-CALL, not latched onto the tree.
            tree.LayoutPixels(200, 80, new PixelOptions { Theme = PrismTheme.Native });
            Assert.Equal(presetBg, tree.Pixels().Row(79)[0]);

            // Metrics change the ARRANGED geometry, in the direction the numbers say, and clearing them
            // restores the preset's exactly.
            tree.LayoutPixels(300, 160, new PixelOptions
            {
                Theme = PrismTheme.Native,
                Metrics = new PixelMetrics { ControlPad = 12, BevelWidth = 6, ButtonPadV = 10 },
            });
            ushort fatH = alpha.Rect.Height;
            Assert.True(fatH > presetH, $"fat {fatH} should exceed preset {presetH}");

            tree.LayoutPixels(300, 160, new PixelOptions { Theme = PrismTheme.Native });
            Assert.Equal(presetH, alpha.Rect.Height);

            // DPI rescales the box model; 96 is the reference, so it is a no-op.
            tree.LayoutPixels(300, 160, new PixelOptions { Theme = PrismTheme.Native, Dpi = 192 });
            Assert.True(alpha.Rect.Height > presetH);
            tree.LayoutPixels(300, 160, new PixelOptions { Theme = PrismTheme.Native, Dpi = 96 });
            Assert.Equal(presetH, alpha.Rect.Height);
        }
    }

    [Fact]
    public void Pixel_options_reject_what_the_library_cannot_honor()
    {
        var (tree, _, _) = BuildPixelTree();
        using (tree)
        {
            tree.LayoutPixels(200, 80, new PixelOptions { Theme = PrismTheme.Light });

            // A FontScale past the cap is a status code, never a silent clamp.
            var over = Assert.Throws<PrismException>(() =>
                tree.LayoutPixels(200, 80, new PixelOptions { FontScale = 9 }));
            Assert.Equal(PrismStatus.Arg, over.Status);

            // A Colors array that is not exactly eight roles is caught managed-side, before the boundary.
            Assert.Throws<ArgumentException>(() =>
                tree.LayoutPixels(200, 80, new PixelOptions { Colors = [1, 2, 3] }));
            Assert.Throws<ArgumentNullException>(() => tree.LayoutPixels(200, 80, (PixelOptions)null!));

            // POSITIVE half: the legal maximum is accepted, so the refusals above are about the values.
            tree.LayoutPixels(200, 80, new PixelOptions
            {
                Theme = PrismTheme.Default,
                Font = PrismFont.Bitmap8x8,
                FontScale = 4,
                Dpi = 144,
                Colors = [0, 1, 2, 3, 4, 5, 6, 7],
                Metrics = new PixelMetrics(),
            });
        }
    }

    [Fact]
    public unsafe void PrismPixelOptions_layout_matches_the_header()
    {
        // The struct crosses by LAYOUT. The header documents sizeof 72 and prism's own build asserts it;
        // this is the managed mirror's half of that agreement.
        Assert.Equal(72, sizeof(PrismPixelOptions));
    }

    [Fact]
    public void The_font_selection_is_measured_with()
    {
        var tree = new PrismTree();
        using (tree)
        {
            var block = new TextBlock(tree, "MMMM");
            tree.Root = new StackPanel(tree, Orientation.Vertical, block);

            tree.LayoutPixels(300, 200, new PixelOptions { Font = PrismFont.Bitmap8x16 });
            ushort tall = block.Rect.Height;
            tree.LayoutPixels(300, 200, new PixelOptions { Font = PrismFont.Bitmap8x8 });
            ushort shortH = block.Rect.Height;
            Assert.True(tall > shortH, $"8x16 {tall} should exceed 8x8 {shortH}");

            // …and font_scale is the size lever a bitmap face has.
            tree.LayoutPixels(300, 200, new PixelOptions { Font = PrismFont.Bitmap8x8, FontScale = 2 });
            Assert.True(block.Rect.Height > shortH);
        }
    }

    // ── the keyboard and Image pixels (c-abi.md §9e) ─────────────────────────────────────────────────
    // No stock control consumes a key edge (the Zig suite proves delivery with a hook on a control), so
    // the managed side asserts the crossing: tags are checked, state is enforced, and an edge nobody takes
    // is reported as not consumed.

    [Fact]
    public void Key_edges_are_state_and_tag_checked_and_unconsumed_by_a_control_that_takes_none()
    {
        var (tree, _, _) = BuildPixelTree();
        using (tree)
        {
            var early = Assert.Throws<PrismException>(() => tree.KeyEdge(PrismKey.A, PrismKeyAction.Down));
            Assert.Equal(PrismStatus.State, early.Status);
            Assert.Equal(PrismStatus.State, Assert.Throws<PrismException>(() => tree.HostFocus(false)).Status);

            tree.LayoutPixels(240, 120, PrismTheme.Native);
            Assert.False(tree.KeyEdge(PrismKey.A, PrismKeyAction.Down, PrismMods.Shift));
            Assert.False(tree.KeyEdge(PrismKey.A, PrismKeyAction.Up));
            tree.HostFocus(false);
            tree.HostFocus(true);

            Assert.Equal(PrismStatus.Arg, Assert.Throws<PrismException>(() => tree.KeyEdge((PrismKey)255, PrismKeyAction.Down)).Status);
            Assert.Equal(PrismStatus.Arg, Assert.Throws<PrismException>(() => tree.KeyEdge(PrismKey.A, (PrismKeyAction)9)).Status);
            Assert.Equal(PrismStatus.Arg, Assert.Throws<PrismException>(() => tree.KeyEdge(PrismKey.A, PrismKeyAction.Down, (PrismMods)0x80)).Status);
        }
    }

    // ── IME composition on the pixel seam (c-abi.md §9j, ABI 5.1) ────────────────────────────────────

    [Fact]
    public void SetPreedit_then_Text_unchanged()
    {
        using var tree = new PrismTree();
        var ti = new TextInput(tree);
        tree.Root = ti;
        tree.LayoutPixels(240, 40, PrismTheme.Native);
        tree.SetFocus(ti);
        tree.SendKey('a');
        tree.SendKey('b');
        Assert.True(tree.SetPreedit("\u306B", 1));
        Assert.Equal("ab", ti.Text);
        Assert.True(tree.SetPreedit(""));
        Assert.Equal("ab", ti.Text);
        Assert.False(tree.TakeCompositionCancel());
    }

    [Fact]
    public void SetPreedit_cursor_is_converted_from_UTF16_to_UTF8_bytes()
    {
        using var tree = new PrismTree();
        var ti = new TextInput(tree);
        tree.Root = ti;
        tree.LayoutPixels(400, 40, PrismTheme.Native);
        tree.SetFocus(ti);

        int AnchorX(string text, int? cursor)
        {
            Assert.True(tree.SetPreedit(text, cursor));
            tree.FramePixels();
            Assert.True(tree.TryGetTextAnchor(out int x, out _, out _, out _));
            return x;
        }

        // A surrogate pair (2 UTF-16 units, 4 UTF-8 bytes) then a 3-byte char (1 unit, 3 bytes): UTF-16 index 2 is UTF-8
        // byte 4 and index 3 is byte 7. The caret sits where a composition ending there puts it.
        const string pre = "\U0001F600\u306B";
        int end = AnchorX(pre, null);
        Assert.Equal(end, AnchorX(pre + "x", 3));
        Assert.True(AnchorX(pre + "x", 3) > AnchorX(pre + "x", 2)); // after the 3-byte char, not mid-way
        Assert.True(AnchorX(pre + "x", 2) > AnchorX(pre + "x", 0));
        // An index inside the surrogate pair rounds down to before it.
        Assert.Equal(AnchorX(pre + "x", 0), AnchorX(pre + "x", 1));
    }

    [Fact]
    public void TryGetTextAnchor_false_without_text_focus()
    {
        var (tree, alpha, _) = BuildPixelTree();
        using (tree)
        {
            Assert.Equal(PrismStatus.State, Assert.Throws<PrismException>(() => tree.TryGetTextAnchor(out _, out _, out _, out _)).Status);
            tree.LayoutPixels(240, 120, PrismTheme.Native);
            tree.SetFocus(alpha);
            Assert.False(tree.TryGetTextAnchor(out int x, out int y, out int w, out int h));
            Assert.Equal((0, 0, 0, 0), (x, y, w, h));
            Assert.False(tree.SetPreedit("x"));
        }
    }

    // ── the pointer stream (c-abi.md §9d) ────────────────────────────────────────────────────────────

    private static (PrismTree tree, Slider slider, List<float> values) BuildSliderTree()
    {
        var tree = new PrismTree();
        var slider = new Slider(tree, 0f, 100f, 1f, 0f);
        var values = new List<float>();
        slider.Changed += (_, v) => values.Add(v);
        tree.Root = new StackPanel(tree, Orientation.Vertical, new TextBlock(tree, "label"), slider);
        tree.LayoutPixels(240, 120, PrismTheme.Native);
        return (tree, slider, values);
    }

    [Fact]
    public void Pointer_stream_drags_a_slider_outside_the_surface_and_a_missed_up_ends_it()
    {
        var (tree, slider, values) = BuildSliderTree();
        using (tree)
        {
            var r = slider.Rect;
            int cx = r.X + r.Width / 2, cy = r.Y + r.Height / 2;

            var down = tree.PointerEvent(PrismPointerKind.Down, cx, cy, PrismPointerButton.Primary, PrismButtons.Primary);
            Assert.Same(slider, down.Hit);
            Assert.True(down.Consumed);
            Assert.True(down.Captured);
            Assert.NotEmpty(values);
            Assert.InRange(values[^1], 30f, 70f);

            tree.PointerEvent(PrismPointerKind.Move, 5000, cy, buttons: PrismButtons.Primary);
            Assert.Equal(100f, values[^1]);
            tree.PointerEvent(PrismPointerKind.Move, -5000, cy, buttons: PrismButtons.Primary);
            Assert.Equal(0f, values[^1]);

            // The page missed the up: a move reporting no button held ends the drag instead of continuing it.
            int n = values.Count;
            var moved = tree.PointerEvent(PrismPointerKind.Move, 5000, cy, buttons: PrismButtons.None);
            Assert.False(moved.Captured);
            Assert.Equal(n, values.Count);

            // The opposite half: a real up after a fresh down ends capture too.
            tree.PointerEvent(PrismPointerKind.Down, cx, cy, buttons: PrismButtons.Primary);
            Assert.False(tree.PointerEvent(PrismPointerKind.Up, cx, cy).Captured);
        }
    }

    [Fact]
    public void Pointer_stream_default_mask_tracks_the_held_button_so_a_default_args_drag_works()
    {
        var (tree, slider, values) = BuildSliderTree();
        using (tree)
        {
            var r = slider.Rect;
            int cx = r.X + r.Width / 2, cy = r.Y + r.Height / 2;
            // No `buttons` anywhere: Down holds Primary, so the Move is a drag and not a missed up.
            Assert.True(tree.PointerEvent(PrismPointerKind.Down, cx, cy).Captured);
            var moved = tree.PointerEvent(PrismPointerKind.Move, 5000, cy);
            Assert.True(moved.Captured);
            Assert.Equal(100f, values[^1]);
            // The Up releases it: the next default Move drags nothing.
            Assert.False(tree.PointerEvent(PrismPointerKind.Up, 5000, cy).Captured);
            int n = values.Count;
            tree.PointerEvent(PrismPointerKind.Move, -5000, cy);
            Assert.Equal(n, values.Count);
        }
    }

    [Fact]
    public void Pointer_stream_tags_are_checked_and_state_is_enforced()
    {
        var tree = new PrismTree();
        using (tree)
        {
            tree.Root = new StackPanel(tree, Orientation.Vertical, new Slider(tree, 0f, 100f, 1f, 0f));
            Assert.Equal(PrismStatus.State, Assert.Throws<PrismException>(() => tree.PointerEvent(PrismPointerKind.Move, 1, 1)).Status);
            Assert.Equal(PrismStatus.State, Assert.Throws<PrismException>(() => tree.PointerWheel(1, 1, 0, 120)).Status);
            Assert.Equal(PrismStatus.State, Assert.Throws<PrismException>(() => tree.ReleaseInput()).Status);

            tree.LayoutPixels(240, 120, PrismTheme.Native);
            Assert.Equal(PrismStatus.Arg, Assert.Throws<PrismException>(() => tree.PointerEvent((PrismPointerKind)9, 1, 1)).Status);
            Assert.Equal(PrismStatus.Arg, Assert.Throws<PrismException>(() => tree.PointerEvent(PrismPointerKind.Down, 1, 1, (PrismPointerButton)7)).Status);
            Assert.Equal(PrismStatus.Arg, Assert.Throws<PrismException>(() => tree.PointerEvent(PrismPointerKind.Down, 1, 1, buttons: (PrismButtons)0x40)).Status);
            Assert.Equal(PrismStatus.Arg, Assert.Throws<PrismException>(() => tree.PointerEvent(PrismPointerKind.Down, 1, 1, mods: (PrismMods)0x80)).Status);
            Assert.Equal(PrismStatus.Arg, Assert.Throws<PrismException>(() => tree.PointerWheel(1, 1, 0, 120, (PrismWheelUnit)9)).Status);
            Assert.Equal(PrismStatus.Arg, Assert.Throws<PrismException>(() => tree.PointerWheel(1, 1, 0, 120, PrismWheelUnit.Line, (PrismMods)0x80)).Status);
        }
    }

    [Fact]
    public void Pointer_stream_release_input_ends_a_drag_and_a_wheel_is_consumed_only_over_a_scroller()
    {
        var (tree, slider, values) = BuildSliderTree();
        using (tree)
        {
            var r = slider.Rect;
            int cx = r.X + r.Width / 2, cy = r.Y + r.Height / 2;
            tree.PointerEvent(PrismPointerKind.Down, cx, cy, buttons: PrismButtons.Primary);
            tree.ReleaseInput();
            int n = values.Count;
            // The capture is gone: a move that claims the button is still held drags nothing.
            tree.PointerEvent(PrismPointerKind.Move, 5000, cy, buttons: PrismButtons.Primary);
            Assert.Equal(n, values.Count);
            tree.ReleaseInput(); // idempotent
        }

        var wt = new PrismTree();
        using (wt)
        {
            var rows = Enumerable.Range(0, 30).Select(i => (Control)new TextBlock(wt, $"row {i}")).ToArray();
            var label = new TextBlock(wt, "label");
            var sv = new ScrollViewer(wt, new StackPanel(wt, Orientation.Vertical, rows));
            wt.Root = new StackPanel(wt, Orientation.Vertical, label, sv);
            wt.LayoutPixels(200, 100, PrismTheme.Native);
            var rs = sv.Rect;
            var rl = label.Rect;
            Assert.True(wt.PointerWheel(rs.X + rs.Width / 2, rs.Y + rs.Height / 2, 0, 360));
            Assert.False(wt.PointerWheel(rl.X + 2, rl.Y + rl.Height / 2, 0, 360));
        }
    }

    private static uint CentreOf(PrismTree tree, Image img)
    {
        tree.FramePixels();
        var r = img.Rect;
        return tree.Pixels().Row(r.Y + r.Height / 2)[r.X + r.Width / 2];
    }

    [Fact]
    public void Image_pixels_bind_paint_and_unbind_on_dispose()
    {
        var tree = new PrismTree();
        using (tree)
        {
            var img = new Image(tree, "pic");
            tree.Root = new StackPanel(tree, Orientation.Vertical, img);
            tree.LayoutPixels(200, 120, PrismTheme.Native);

            var src = new uint[16];
            Array.Fill(src, 0x00ABCDEFu);
            uint before = CentreOf(tree, img);
            Assert.NotEqual(0x00ABCDEFu, before);

            var pin = img.BindPixels(src, 4, 4);
            Assert.Equal(0x00ABCDEFu, CentreOf(tree, img));

            // A short array is refused and the bound source keeps showing.
            Assert.Equal(PrismStatus.Arg, Assert.Throws<PrismException>(() => img.BindPixels(new uint[15], 4, 4)).Status);
            Assert.Equal(0x00ABCDEFu, CentreOf(tree, img));

            pin.Dispose();
            Assert.NotEqual(0x00ABCDEFu, CentreOf(tree, img));
            pin.Dispose(); // idempotent

            // Disposing a pin AFTER the tree is gone must not touch freed native memory.
            var late = img.BindPixels(src, 4, 4);
            tree.Dispose();
            late.Dispose();
        }
    }

    [Fact]
    public void Image_pixels_pin_is_released_when_the_tree_is_disposed_even_if_the_pin_never_was()
    {
        var tree = new PrismTree();
        var img = new Image(tree, "pic");
        tree.Root = new StackPanel(tree, Orientation.Vertical, img);
        tree.LayoutPixels(200, 120, PrismTheme.Native);
        var pin = img.BindPixels(new uint[16], 4, 4);
        Assert.True(pin.IsPinned);
        tree.Dispose(); // the host never disposed `pin`
        Assert.False(pin.IsPinned);
        pin.Dispose(); // still safe after
    }
}
