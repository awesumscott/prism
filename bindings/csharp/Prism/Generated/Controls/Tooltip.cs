using System.Text;
using Prism.Native;

namespace Prism.Controls;

// GENERATED (c-abi.md §12) from src/cabi/spec.zig's tooltip entry.
public sealed class Tooltip : Control
{
    public unsafe Tooltip(PrismTree tree, string text) : base(tree, Create(tree, text))
    {
    }

    private static unsafe nint Create(PrismTree tree, string text)
    {
        var bytes = Encoding.UTF8.GetBytes(text);
        fixed (byte* p = bytes)
        {
            return PrismTree.CheckHandle(tree, NativeMethods.prism_tooltip_new(tree.Handle, p, (nuint)bytes.Length), nameof(NativeMethods.prism_tooltip_new));
        }
    }
}
