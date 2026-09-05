using System.Runtime.InteropServices;
using Prism.Native;

namespace Prism.Controls;

// GENERATED (c-abi.md §12) from src/cabi/spec.zig's completionpopup entry (01M1ST0DX). Ctor only:
// `on_accept`'s `(ctx, []const u8)` shape needs a `prism_str_fn`-style callback the class-B/D lane's
// region owns (see spec.zig's comment on this entry) — filed (01M1SZMYSK), not wired here.
public sealed class CompletionPopup : Control
{
    public unsafe CompletionPopup(PrismTree tree, string[] candidates) : base(tree, Create(tree, candidates))
    {
    }

    private static unsafe nint Create(PrismTree tree, string[] candidates)
    {
        var handles = new List<GCHandle>();
        try
        {
            var ptrs = new byte*[candidates.Length];
            var lens = new nuint[candidates.Length];
            for (int i = 0; i < candidates.Length; i++)
            {
                DescMarshal.PinUtf8(candidates[i], handles, out ptrs[i], out lens[i]);
            }
            fixed (byte** ptrsPtr = ptrs)
            fixed (nuint* lensPtr = lens)
            {
                return PrismTree.CheckHandle(
                    tree,
                    NativeMethods.prism_completionpopup_new(tree.Handle, ptrsPtr, lensPtr, (nuint)candidates.Length),
                    nameof(NativeMethods.prism_completionpopup_new));
            }
        }
        finally
        {
            DescMarshal.FreeAll(handles);
        }
    }
}
