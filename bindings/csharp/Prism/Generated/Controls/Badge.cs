using System.Text;
using Prism.Native;

namespace Prism.Controls;

// GENERATED (c-abi.md §12) from src/cabi/spec.zig's badge entry.
public sealed class Badge : Control
{
    public unsafe Badge(PrismTree tree, string text) : base(tree, Create(tree, text))
    {
    }

    private static unsafe nint Create(PrismTree tree, string text)
    {
        tree.CheckThread();
        var textBytes = Encoding.UTF8.GetBytes(text);
        fixed (byte* textPtr = textBytes)
        {
            return PrismTree.CheckHandle(tree, NativeMethods.prism_badge_new(tree.Handle, textPtr, (nuint)textBytes.Length), nameof(NativeMethods.prism_badge_new));
        }
    }

}
