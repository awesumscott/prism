using Prism;
using Prism.Controls;

namespace Prism.Tests;

/// <summary>The keystroke wire form (01M970B84, c-abi.md §9j): a text scalar or a chord, never a command code.</summary>
public class KeystrokeTests
{
    [Fact]
    public void SendKey_rejects_control_characters_and_old_codes()
    {
        using var tree = new PrismTree();
        var ti = new TextInput(tree);
        tree.Root = ti;
        tree.Layout(20, 1);
        tree.SetFocus(ti);
        var e1 = Assert.Throws<PrismException>(() => tree.SendKey('\r'));
        Assert.Equal(PrismStatus.Arg, e1.Status);
        var e2 = Assert.Throws<PrismException>(() => tree.SendKey(0x19));
        Assert.Equal(PrismStatus.Arg, e2.Status);
        Assert.Equal("", ti.Text);
    }

    [Fact]
    public void SendKey_PUA_is_text()
    {
        using var tree = new PrismTree();
        var ti = new TextInput(tree);
        tree.Root = ti;
        tree.Layout(20, 1);
        tree.SetFocus(ti);
        // U+F003 was Down. Whether the field inserts it is the text controls' task (keystrokes 8/11); here it
        // is accepted as text and never acts as a command.
        tree.SendKey(0xF003);
        Assert.True(ti.Text == "" || ti.Text == "");
    }

    [Fact]
    public void Key_Chord_matches_header()
    {
        Assert.Equal(0x80000131u, Key.Chord(PrismKey.Tab, PrismMods.Shift));
        Assert.Equal(0x80000131u, Key.BackTab);
        Assert.Equal(0x80000040u, Key.Up);
    }
}
