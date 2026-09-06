using System.Text;
using Prism.Native;

namespace Prism.Controls;

// GENERATED (c-abi.md §12) from src/cabi/spec.zig's card entry.
public sealed class Card : Control
{
    public unsafe Card(PrismTree tree, string title, Control child) : base(tree, Create(tree, title, child))
    {
    }

    private static unsafe nint Create(PrismTree tree, string title, Control child)
    {
        tree.CheckThread();
        var titleBytes = Encoding.UTF8.GetBytes(title);
        ArgumentNullException.ThrowIfNull(child);
        fixed (byte* titlePtr = titleBytes)
        {
            return PrismTree.CheckHandle(tree, NativeMethods.prism_card_new(tree.Handle, titlePtr, (nuint)titleBytes.Length, child.Handle), nameof(NativeMethods.prism_card_new));
        }
    }

}
