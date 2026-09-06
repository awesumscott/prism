using System.Text;
using Prism.Native;

namespace Prism.Controls;

// GENERATED (c-abi.md §12) from src/cabi/spec.zig's expander entry.
public sealed class Expander : Control
{
    public unsafe Expander(PrismTree tree, string title, Control content) : base(tree, Create(tree, title, content))
    {
    }

    private static unsafe nint Create(PrismTree tree, string title, Control content)
    {
        tree.CheckThread();
        var titleBytes = Encoding.UTF8.GetBytes(title);
        ArgumentNullException.ThrowIfNull(content);
        fixed (byte* titlePtr = titleBytes)
        {
            return PrismTree.CheckHandle(tree, NativeMethods.prism_expander_new(tree.Handle, titlePtr, (nuint)titleBytes.Length, content.Handle), nameof(NativeMethods.prism_expander_new));
        }
    }

}
