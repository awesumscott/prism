using System.Text;
using Prism.Native;

namespace Prism.Controls;

// GENERATED (c-abi.md §12) from src/cabi/spec.zig's image entry.
// Image also carries a HAND export beside this mechanical entry (spec.zig's module doc
// comment) -- see bindings/csharp/Prism/Controls/Image.Extra.cs for that half.
public sealed partial class Image : Control
{
    public unsafe Image(PrismTree tree, string alt) : base(tree, Create(tree, alt))
    {
    }

    private static unsafe nint Create(PrismTree tree, string alt)
    {
        tree.CheckThread();
        var altBytes = Encoding.UTF8.GetBytes(alt);
        fixed (byte* altPtr = altBytes)
        {
            return PrismTree.CheckHandle(tree, NativeMethods.prism_image_new(tree.Handle, altPtr, (nuint)altBytes.Length), nameof(NativeMethods.prism_image_new));
        }
    }

}
