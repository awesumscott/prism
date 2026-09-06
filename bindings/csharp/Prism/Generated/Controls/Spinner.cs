using Prism.Native;

namespace Prism.Controls;

// GENERATED (c-abi.md §12) from src/cabi/spec.zig's spinner entry.
public sealed class Spinner : Control
{
    public Spinner(PrismTree tree) : base(tree, Create(tree))
    {
    }

    private static nint Create(PrismTree tree)
    {
        tree.CheckThread();
        return PrismTree.CheckHandle(tree, NativeMethods.prism_spinner_new(tree.Handle), nameof(NativeMethods.prism_spinner_new));
    }

}
