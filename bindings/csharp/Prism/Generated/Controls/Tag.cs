using System.Text;
using Prism.Native;

namespace Prism.Controls;

// GENERATED (c-abi.md §12) from src/cabi/spec.zig's tag entry.
// Tag also carries a HAND export beside this mechanical entry (spec.zig's module doc
// comment) -- see bindings/csharp/Prism/Controls/Tag.Extra.cs for that half.
public sealed partial class Tag : Control
{
    public unsafe Tag(PrismTree tree, string label) : base(tree, Create(tree, label))
    {
    }

    private static unsafe nint Create(PrismTree tree, string label)
    {
        tree.CheckThread();
        var labelBytes = Encoding.UTF8.GetBytes(label);
        fixed (byte* labelPtr = labelBytes)
        {
            return PrismTree.CheckHandle(tree, NativeMethods.prism_tag_new(tree.Handle, labelPtr, (nuint)labelBytes.Length), nameof(NativeMethods.prism_tag_new));
        }
    }

}
