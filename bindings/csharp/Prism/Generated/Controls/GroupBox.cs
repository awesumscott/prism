using System.Text;
using Prism.Native;

namespace Prism.Controls;

// GENERATED (c-abi.md §12) from src/cabi/spec.zig's groupbox entry.
public sealed class GroupBox : Control
{
    public unsafe GroupBox(PrismTree tree, string title, Control child) : base(tree, Create(tree, title, child))
    {
    }

    private static unsafe nint Create(PrismTree tree, string title, Control child)
    {
        ArgumentNullException.ThrowIfNull(child);
        var bytes = Encoding.UTF8.GetBytes(title);
        fixed (byte* p = bytes)
        {
            return PrismTree.CheckHandle(tree, NativeMethods.prism_groupbox_new(tree.Handle, p, (nuint)bytes.Length, child.Handle), nameof(NativeMethods.prism_groupbox_new));
        }
    }
}
