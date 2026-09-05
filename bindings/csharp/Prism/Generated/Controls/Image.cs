using System.Text;
using Prism.Native;

namespace Prism.Controls;

// GENERATED (c-abi.md §12) from src/cabi/spec.zig's image entry. The `initSized` (explicit w/h) ctor
// variant is a distinct ctor_fn the table's one-ctor-per-spec shape can't express alongside plain
// `init`; omitted (str ctor only, per the task body).
public sealed class Image : Control
{
    public unsafe Image(PrismTree tree, string alt) : base(tree, Create(tree, alt))
    {
    }

    private static unsafe nint Create(PrismTree tree, string alt)
    {
        var bytes = Encoding.UTF8.GetBytes(alt);
        fixed (byte* p = bytes)
        {
            return PrismTree.CheckHandle(tree, NativeMethods.prism_image_new(tree.Handle, p, (nuint)bytes.Length), nameof(NativeMethods.prism_image_new));
        }
    }
}
