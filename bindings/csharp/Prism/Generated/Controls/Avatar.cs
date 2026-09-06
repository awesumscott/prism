using System.Text;
using Prism.Native;

namespace Prism.Controls;

// GENERATED (c-abi.md §12) from src/cabi/spec.zig's avatar entry.
public sealed class Avatar : Control
{
    public unsafe Avatar(PrismTree tree, string initials) : base(tree, Create(tree, initials))
    {
    }

    private static unsafe nint Create(PrismTree tree, string initials)
    {
        tree.CheckThread();
        var initialsBytes = Encoding.UTF8.GetBytes(initials);
        fixed (byte* initialsPtr = initialsBytes)
        {
            return PrismTree.CheckHandle(tree, NativeMethods.prism_avatar_new(tree.Handle, initialsPtr, (nuint)initialsBytes.Length), nameof(NativeMethods.prism_avatar_new));
        }
    }

}
