using System.Runtime.InteropServices;
using Prism.Native;

namespace Prism.Controls;

// GENERATED (c-abi.md §12) from src/cabi/spec.zig's completionpopup entry.
// CompletionPopup also carries a HAND export beside this mechanical entry (spec.zig's module doc
// comment) -- see bindings/csharp/Prism/Controls/CompletionPopup.Extra.cs for that half.
public sealed partial class CompletionPopup : Control
{
    public unsafe CompletionPopup(PrismTree tree, string[] candidates) : base(tree, Create(tree, candidates))
    {
    }

    private static unsafe nint Create(PrismTree tree, string[] candidates)
    {
        tree.CheckThread();
        var handles = new global::System.Collections.Generic.List<GCHandle>(); // qualified: Prism.Controls.List (01M1SZMYSK) collides with the bare name
        try
        {
        ArgumentNullException.ThrowIfNull(candidates);
        var candidatesPtrs = new byte*[candidates.Length];
        var candidatesLens = new nuint[candidates.Length];
        for (int i = 0; i < candidates.Length; i++)
        {
            DescMarshal.PinUtf8(candidates[i], handles, out candidatesPtrs[i], out candidatesLens[i]);
        }
        fixed (byte** candidatesPtrsPtr = candidatesPtrs)
        fixed (nuint* candidatesLensPtr = candidatesLens)
        {
            return PrismTree.CheckHandle(tree, NativeMethods.prism_completionpopup_new(tree.Handle, candidatesPtrsPtr, candidatesLensPtr, (nuint)candidates.Length), nameof(NativeMethods.prism_completionpopup_new));
        }
        }
        finally
        {
            DescMarshal.FreeAll(handles);
        }
    }

}
