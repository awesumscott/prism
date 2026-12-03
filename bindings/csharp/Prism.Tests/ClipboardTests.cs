using Prism;

namespace Prism.Tests;

/// <summary>PrismTree.SetClipboardText (01M8X8EN5): prism_clipboard_set_text through the binding. A test process runs no
/// terminal or window loop, so there is no host with a clipboard: the honest answer is Unsupported, and it must not
/// throw for text the host would have taken (multi-byte, empty). The Ok path needs a running host and is Zig-side
/// (cabi_test.zig, a fake sink) and by hand.</summary>
public class ClipboardTests
{
    [Fact]
    public void SetClipboardText_with_no_running_host_is_Unsupported_for_ASCII_multibyte_and_empty_text()
    {
        using var tree = new PrismTree();
        Assert.Equal(ClipboardResult.Unsupported, tree.SetClipboardText("01M8X8EN5"));
        Assert.Equal(ClipboardResult.Unsupported, tree.SetClipboardText("ID ✓ \U0001F600"));
        Assert.Equal(ClipboardResult.Unsupported, tree.SetClipboardText(""));
    }

    [Fact]
    public void SetClipboardText_null_is_an_argument_error_not_a_native_call()
    {
        using var tree = new PrismTree();
        Assert.Throws<ArgumentNullException>(() => tree.SetClipboardText(null!));
    }
}
