using Prism;
using Prism.Controls;
using Prism.Signals;

namespace Prism.Tests;

/// <summary>Covers the 31 new generated controls (c-abi.md §12 / src/cabi/spec.zig) — a per-control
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

        // 01M1ST0DE's 17 additions.
        var badge = new Badge(tree, "3");
        var tooltip = new Tooltip(tree, "hint");
        var nud = new NumericUpDown(tree, 0, 10, 1, 5);
        var pagination = new Pagination(tree, 5, 0);
        var datePicker = new DatePicker(tree, 2026, 9, 5);
        var card = new Card(tree, "Card", new TextBlock(tree, "body"));
        var expander = new Expander(tree, "Section", new TextBlock(tree, "content"));
        var popup = new Popup(tree, new TextBlock(tree, "popup body"));
        var dock = new DockPanel(tree, new TextBlock(tree, "d1"), new TextBlock(tree, "d2"));
        var uniform = new UniformGrid(tree, new TextBlock(tree, "u1"), new TextBlock(tree, "u2"));
        var wrap = new WrapPanel(tree, new TextBlock(tree, "w1"), new TextBlock(tree, "w2"));
        var rebar = new Rebar(tree, new ToolBar(tree, new Button(tree, "Cut")));
        var toolbar = new ToolBar(tree, new Button(tree, "OK"));
        var tileBox = new TileBox(tree, TileOrientation.Horizontal);
        var image = new Image(tree, "alt text");
        var timePicker = new TimePicker(tree, 14, 30);
        var colorPicker = new ColorPicker(tree, Color.Red);

        var root = new StackPanel(tree, Orientation.Vertical,
            avatar, spinner, progress, slider, scrollbar, stepper, calendar,
            group, mount, canvas, split, windowLeaf, tag, separator,
            badge, tooltip, nud, pagination, datePicker, card, expander, popup,
            dock, uniform, wrap, rebar, toolbar, tileBox, image, timePicker, colorPicker,
            leaf);
        tree.Root = root;
        // A pure construction/layout smoke test (not a geometry test — some of these have real chrome,
        // e.g. GroupBox's border, and a fixed StackPanel arrange can clip surplus content rather than
        // scroll, so asserting exact rendered substrings here would be measuring geometry, not
        // construction). Proving nothing throws across all 31 new wrappers plus a full Layout/Frame
        // pass is exactly the "construct every generated wrapper" coverage this test exists for.
        tree.Layout(200, 400);
        tree.Frame();
        Assert.Contains("[AB]", tree.Text()); // the first child (Avatar) really painted, not just "did not throw"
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
        slider.BindValue(sig);
        var ex = Assert.Throws<PrismException>(() => slider.Value = 9);
        Assert.Equal(PrismStatus.State, ex.Status);
        slider.UnbindValue();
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
        stepper.UnbindStep();
    }

    [Fact]
    public void Calendar_binds_a_ByteSignal_for_the_selected_day()
    {
        using var tree = new PrismTree();
        var calendar = new Calendar(tree, 2026, 9);
        tree.Root = calendar;
        tree.Layout(24, 8);

        var sig = new ByteSignal(tree, 15);
        calendar.BindDay(sig);
        Assert.Same(sig, calendar.BoundSignal);
        // N7 (01M1TAHM6C): BindDay's OWN invalidate (BUG-3, cabi review 01M1SQ5S3P) already dirties the
        // tree -- without consuming that here, the LATER Frame() below would read true regardless of
        // whether the signal set itself did anything, making this whole test vacuous against a dead
        // binding. Consume it first so the assertion below can only pass because the SIGNAL set repainted.
        tree.Frame();

        // Calendar's selected-day highlight is COLOR-only (the Zig-side generator's isColorOnlyRender
        // twin) -- no glyph changes, so `Frame()`'s own painted=true is the observable evidence a bound
        // set actually repainted (rather than a dead binding silently doing nothing).
        sig.Value = 20;
        Assert.True(tree.Frame());
        Assert.Equal((byte)20, sig.Value);

        calendar.UnbindDay();
        Assert.Null(calendar.BoundSignal);
    }

    [Fact]
    public void Calendar_rebinding_the_same_signal_stays_alive_BUG_C()
    {
        // BUG-C (01M1T2JKAH, fixed in cabi's emitZigBind): trySubscribe is idempotent -- re-binding the
        // SAME signal must not unsubscribe it. Proven here from the C# side: bind sig twice, then a
        // value change must still repaint (a regression would silently leave the second Bind's
        // unconditional unsubscribe having killed the live subscription).
        using var tree = new PrismTree();
        var calendar = new Calendar(tree, 2026, 9);
        tree.Root = calendar;
        tree.Layout(24, 8);
        var sig = new ByteSignal(tree, 1);

        calendar.BindDay(sig);
        calendar.BindDay(sig); // same signal, twice
        Assert.Same(sig, calendar.BoundSignal);
        tree.Frame(); // N7 (01M1TAHM6C): consume BindDay's own invalidate -- see the sibling test's comment

        sig.Value = 12;
        Assert.True(tree.Frame()); // still subscribed -- a dead binding would never repaint here
    }

    [Fact]
    public void Mount_swaps_its_child_and_releases_the_outgoing_one_for_reuse()
    {
        using var tree = new PrismTree();
        var a = new TextBlock(tree, "AAA");
        var b = new TextBlock(tree, "BBB");
        var mount = new Mount(tree, a);
        tree.Root = mount;
        tree.Layout(10, 1);
        Assert.Contains("AAA", tree.Text());
        Assert.DoesNotContain("BBB", tree.Text());

        mount.SetChild(b);
        tree.Frame();
        Assert.Contains("BBB", tree.Text());
        Assert.DoesNotContain("AAA", tree.Text());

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
        // `Orientation` only DECLARES Vertical/Horizontal, but it is a plain byte-backed C# enum, so a
        // cast can still smuggle an out-of-range tag past the compiler — exactly the shape
        // `cabi.checkedEnum` exists to reject at the native ctor, not merely at the C# type system.
        var ex = Assert.Throws<PrismException>(() => new ScrollBar(tree, (Orientation)99));
        Assert.Equal(PrismStatus.Arg, ex.Status);
    }

    // ── 01M1ST0DE: setter/bind/callback round-trips for the new controls that have one ──────────────

    [Fact]
    public void NumericUpDown_set_value_fires_Changed_and_bind_guards_the_raw_setter()
    {
        using var tree = new PrismTree();
        var nud = new NumericUpDown(tree, 0, 10, 1, 0);
        float? last = null;
        nud.Changed += (_, v) => last = v;

        nud.Value = 7;
        Assert.Equal(7, last);

        var sig = new FloatSignal(tree, 2);
        nud.BindValue(sig);
        var ex = Assert.Throws<PrismException>(() => nud.Value = 9);
        Assert.Equal(PrismStatus.State, ex.Status);
        nud.UnbindValue();
        nud.Value = 9; // fine once unbound
    }

    [Fact]
    public void Pagination_set_page_fires_Changed_and_bind_guards_the_raw_setter()
    {
        using var tree = new PrismTree();
        var pagination = new Pagination(tree, 5, 0);
        uint? last = null;
        pagination.Changed += (_, v) => last = v;

        pagination.Page = 3;
        Assert.Equal((uint)3, last);

        var sig = new UIntSignal(tree, 1);
        pagination.BindPage(sig);
        Assert.Throws<PrismException>(() => pagination.Page = 4);
        pagination.UnbindPage();
        pagination.Page = 4; // fine once unbound
    }

    [Fact]
    public void TimePicker_set_hour_and_minute_fire_Changed_and_binds_guard_the_raw_setters()
    {
        using var tree = new PrismTree();
        var tp = new TimePicker(tree, 12, 0);
        (byte hour, byte minute)? last = null;
        tp.Changed += (_, h, m) => last = (h, m);

        tp.Hour = 15;
        Assert.Equal((byte)15, last!.Value.hour);
        tp.Minute = 45;
        Assert.Equal((byte)45, last!.Value.minute);

        var hourSig = new ByteSignal(tree, 3);
        tp.BindHour(hourSig);
        var ex = Assert.Throws<PrismException>(() => tp.Hour = 8);
        Assert.Equal(PrismStatus.State, ex.Status);
        tp.UnbindHour();
        tp.Hour = 8; // fine once unbound

        var minuteSig = new ByteSignal(tree, 5);
        tp.BindMinute(minuteSig);
        Assert.Throws<PrismException>(() => tp.Minute = 20);
        tp.UnbindMinute();
        tp.Minute = 20; // fine once unbound
    }

    [Fact]
    public void ColorPicker_on_change_fires_with_the_new_Color_via_SetSelected_semantics()
    {
        using var tree = new PrismTree();
        var picker = new ColorPicker(tree, Color.Black);
        Color? last = null;
        picker.Changed += (_, c) => last = c;

        // ColorPicker has no generated setter (setSelected takes a checked enum, out of the setter
        // vocabulary — see spec.zig's SetterKind doc), so on_change is driven the way the control itself
        // changes selection: a key press (Right = next palette entry). Exercised via Invoke isn't
        // applicable here (no verb action); SendKey through the tree drives the real key-handling path.
        tree.Root = picker;
        tree.Layout(24, 2);
        tree.SetFocus(picker);
        tree.SendKey(Key.Right);

        Assert.Equal(Color.Red, last); // Black (idx 0) → Red (idx 1)
    }

    // ── class B hand adapters (01M1ST0DP): TextInput / TextArea / Console / Repl ─────────────────────

    [Fact]
    public void TextInput_types_through_SendKey_binds_output_and_fires_Changed_and_Submitted()
    {
        using var tree = new PrismTree();
        var ti = new TextInput(tree);
        tree.Root = ti;
        tree.Layout(20, 1);
        tree.SetFocus(ti);

        string? changed = null;
        ti.Changed += (_, v) => changed = v;
        var sig = new StringSignal(tree, "");
        ti.BindOutput(sig);

        tree.SendKey('a');
        tree.SendKey('b');
        Assert.Equal("ab", ti.Text);
        Assert.Equal("ab", changed);
        Assert.Equal("ab", sig.Value);

        string? submitted = null;
        ti.Submitted += (_, v) => submitted = v;
        tree.SendKey(Key.Enter);
        Assert.Equal("ab", submitted);

        ti.Mask = true;
        ti.Foreground = Color.Red;
    }

    [Fact]
    public void TextArea_set_text_get_text_round_trip_across_lines_and_on_change_fires()
    {
        using var tree = new PrismTree();
        var ta = new TextArea(tree);
        tree.Root = ta;
        tree.Layout(20, 4);

        ta.Text = "one\ntwo";
        Assert.Equal("one\ntwo", ta.Text);

        int hits = 0;
        string? seen = null;
        ta.Changed += (_, v) => { hits++; seen = v; };
        tree.SetFocus(ta);
        tree.SendKey('!');
        Assert.Equal(1, hits);
        Assert.Equal("one\ntwo!", ta.Text);
        Assert.Equal("one\ntwo!", seen);

        var ex = Assert.Throws<PrismException>(() => ta.Text = new string('x', 4097));
        Assert.Equal(PrismStatus.Arg, ex.Status);
        Assert.Equal("one\ntwo!", ta.Text); // a refused set leaves the content untouched
        ta.Text = new string('x', 200); // a long line is fine: capacity is bytes
        Assert.Equal(200, ta.Text.Length);
    }

    [Fact]
    public void TextArea_AppendLine_appends_a_line()
    {
        using var tree = new PrismTree();
        var ta = new TextArea(tree);
        tree.Root = ta;
        tree.Layout(20, 4);

        string? seen = null;
        ta.Changed += (_, v) => seen = v;
        ta.AppendLine("first");
        ta.AppendLine("second");
        Assert.Equal("first\nsecond", ta.Text);
        Assert.Equal("first\nsecond", seen);
    }

    [Fact]
    public void Console_appends_lines_sets_prompt_and_fires_Submitted_from_the_input_line()
    {
        using var tree = new PrismTree();
        var con = new Prism.Controls.Console(tree); // disambiguate vs System.Console (implicit global using)
        tree.Root = con;
        tree.Layout(20, 4);

        con.AppendLine("welcome");
        Assert.Equal(1, con.LineCount);
        Assert.Equal("welcome", con.GetLine(0));
        con.Prompt = "$ ";

        string? submitted = null;
        con.Submitted += (_, v) => submitted = v;
        tree.SetFocus(con);
        tree.SendKey('h');
        tree.SendKey('i');
        tree.SendKey(Key.Enter);
        Assert.Equal("hi", submitted);
    }

    [Fact]
    public void Repl_appends_binds_output_and_records_history_from_a_submit()
    {
        using var tree = new PrismTree();
        var repl = new Repl(tree);
        tree.Root = repl;
        tree.Layout(20, 4);

        repl.AppendLine("boot ok");
        Assert.Equal(1, repl.LineCount);
        repl.Prompt = "> ";

        var sig = new StringSignal(tree, "");
        repl.BindOutput(sig);
        tree.SetFocus(repl);
        tree.SendKey('h');
        tree.SendKey('i');
        tree.SendKey(Key.Enter);

        Assert.Equal("hi", sig.Value);
        Assert.Equal(1, repl.HistoryCount);
        Assert.Equal("hi", repl.GetHistory(0));
    }

    // ── class D hand adapters (01M1ST0E4): RadioButton / Tag.initClosable / RemotePane / ScrollViewer ──

    [Fact]
    public void RadioButton_group_selection_swaps_through_a_shared_UIntSignal_and_fires_Changed()
    {
        using var tree = new PrismTree();
        var group = new UIntSignal(tree, 0);
        var alpha = new RadioButton(tree, "Alpha", 0, group);
        var beta = new RadioButton(tree, "Beta", 1, group);
        uint? last = null;
        beta.Changed += (_, v) => last = v;
        uint? alphaLast = null;
        alpha.Changed += (_, v) => alphaLast = v;

        tree.Root = new StackPanel(tree, Orientation.Vertical, alpha, beta);
        tree.Layout(30, 2);
        Assert.Contains("•", tree.RowText(0)); // Alpha selected
        Assert.DoesNotContain("•", tree.RowText(1));

        group.Value = 1; // select Beta directly through the shared signal (repaint only, no on_change)
        tree.Frame();
        Assert.DoesNotContain("•", tree.RowText(0));
        Assert.Contains("•", tree.RowText(1));
        Assert.Null(last); // a raw signal set never fires an instance's on_change (only its own select() does)

        tree.SetFocus(beta);
        tree.SendKey(' '); // beta is already selected -- select() is idempotent, on_change does not re-fire
        Assert.Null(last);

        tree.SetFocus(alpha);
        tree.SendKey(' '); // alpha becomes selected via ITS OWN select() -- fires alpha's on_change, not beta's
        Assert.Equal(0u, alphaLast);
        Assert.Null(last);
    }

    [Fact]
    public void Tag_closable_fires_its_close_callback_from_both_the_keyboard_and_Invoke()
    {
        using var tree = new PrismTree();
        int hits = 0;
        var tag = new Tag(tree, "chip", 0, _ => hits++);
        tree.Root = tag;
        tree.Layout(20, 1);
        tree.SetFocus(tag);
        tree.SendKey(Key.Enter);
        Assert.Equal(1, hits);

        tag.Invoke(Verb.Invoke);
        Assert.Equal(2, hits);
    }

    [Fact]
    public void RemotePane_reconstructs_a_projection_captured_via_Semantic_from_another_control()
    {
        using var tree = new PrismTree();
        var btn = new Button(tree, "OK");
        btn.Id = "b1";
        tree.Root = btn;
        tree.Layout(20, 1);
        var wire = tree.Semantic();

        var pane = new RemotePane(tree, 99, new ushort[] { 1 });
        pane.SetProjection(wire.Bytes);
        Assert.False(pane.IsTruncated);
    }

    [Fact]
    public void ScrollViewer_clips_its_child_and_set_scroll_reveals_content_below_the_fold()
    {
        using var tree = new PrismTree();
        var panel = new StackPanel(tree, Orientation.Vertical,
            new TextBlock(tree, "L0"), new TextBlock(tree, "L1"), new TextBlock(tree, "L2"));
        var sv = new ScrollViewer(tree, panel);
        tree.Root = sv;
        tree.Layout(10, 2); // viewport only 2 rows tall

        Assert.Contains("L0", tree.Text());
        Assert.DoesNotContain("L2", tree.Text());

        sv.SetScroll(0, 1);
        tree.Frame();
        Assert.Contains("L2", tree.Text());
    }
}
