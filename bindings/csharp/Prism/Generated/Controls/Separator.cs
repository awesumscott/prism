using Prism.Native;

namespace Prism.Controls;

// GENERATED (c-abi.md §12) from src/cabi/spec.zig's separator entry (ctor_fn override: initOriented).
public sealed class Separator : Control
{
    public Separator(PrismTree tree, Orientation orientation) : base(tree, Create(tree, orientation))
    {
    }

    private static nint Create(PrismTree tree, Orientation orientation)
    {
        return PrismTree.CheckHandle(tree, NativeMethods.prism_separator_new(tree.Handle, (byte)orientation), nameof(NativeMethods.prism_separator_new));
    }
}
