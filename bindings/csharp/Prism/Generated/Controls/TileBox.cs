using Prism.Native;

namespace Prism.Controls;

// GENERATED (c-abi.md §12) from src/cabi/spec.zig's tilebox entry.
public sealed class TileBox : Control
{
    public TileBox(PrismTree tree, TileOrientation orientation) : base(tree, Create(tree, orientation))
    {
    }

    private static nint Create(PrismTree tree, TileOrientation orientation)
    {
        tree.CheckThread();
        return PrismTree.CheckHandle(tree, NativeMethods.prism_tilebox_new(tree.Handle, (byte)orientation), nameof(NativeMethods.prism_tilebox_new));
    }

}
