using System.Runtime.InteropServices;
using Prism.Native;

namespace Prism.Controls;

// GENERATED (c-abi.md §12) from src/cabi/spec.zig's statusbar entry.
// StatusBar also carries a HAND export beside this mechanical entry (spec.zig's module doc
// comment) -- see bindings/csharp/Prism/Controls/StatusBar.Extra.cs for that half.
public sealed partial class StatusBar : Control
{
    public unsafe StatusBar(PrismTree tree, string[] panes) : base(tree, Create(tree, panes))
    {
    }

    private static unsafe nint Create(PrismTree tree, string[] panes)
    {
        tree.CheckThread();
        var handles = new global::System.Collections.Generic.List<GCHandle>(); // qualified: Prism.Controls.List (01M1SZMYSK) collides with the bare name
        try
        {
        ArgumentNullException.ThrowIfNull(panes);
        var panesPtrs = new byte*[panes.Length];
        var panesLens = new nuint[panes.Length];
        for (int i = 0; i < panes.Length; i++)
        {
            DescMarshal.PinUtf8(panes[i], handles, out panesPtrs[i], out panesLens[i]);
        }
        fixed (byte** panesPtrsPtr = panesPtrs)
        fixed (nuint* panesLensPtr = panesLens)
        {
            return PrismTree.CheckHandle(tree, NativeMethods.prism_statusbar_new(tree.Handle, panesPtrsPtr, panesLensPtr, (nuint)panes.Length), nameof(NativeMethods.prism_statusbar_new));
        }
        }
        finally
        {
            DescMarshal.FreeAll(handles);
        }
    }

}
