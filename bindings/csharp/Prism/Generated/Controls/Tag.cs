using System.Text;
using Prism.Native;

namespace Prism.Controls;

// GENERATED (c-abi.md §12) from src/cabi/spec.zig's tag entry. The `initClosable` (with-close-affordance)
// ctor variant is NOT covered by the table (an Action ctor arg doesn't fit the generic vocabulary) — see
// the generator task's report for the filed follow-on.
public sealed class Tag : Control
{
    public unsafe Tag(PrismTree tree, string label) : base(tree, Create(tree, label))
    {
    }

    private static unsafe nint Create(PrismTree tree, string label)
    {
        var bytes = Encoding.UTF8.GetBytes(label);
        fixed (byte* p = bytes)
        {
            return PrismTree.CheckHandle(tree, NativeMethods.prism_tag_new(tree.Handle, p, (nuint)bytes.Length), nameof(NativeMethods.prism_tag_new));
        }
    }
}
