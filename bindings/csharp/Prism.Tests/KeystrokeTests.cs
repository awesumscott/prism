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
        // U+F004 was Left: as text it is inserted between the letters, never a caret move.
        tree.SendKey('a');
        tree.SendKey(0xF004);
        tree.SendKey('b');
        Assert.Equal("a\uF004b", ti.Text);
    }

    [Fact]
    public void Key_Chord_matches_header()
    {
        Assert.Equal(0x80000131u, Key.Chord(PrismKey.Tab, PrismMods.Shift));
        Assert.Equal(0x80000131u, Key.BackTab);
        Assert.Equal(0x80000040u, Key.Up);
    }
}
