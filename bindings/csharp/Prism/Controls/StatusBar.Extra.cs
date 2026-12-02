using System.Runtime.InteropServices;
using Prism.Native;

namespace Prism.Controls;

// HAND HALF of StatusBar (BUG-F, 01M1T2JKAH) — StatusBar's spec.zig entry is mechanical (the plain
// `StatusBar(panes)` ctor lives in Generated/Controls/StatusBar.cs), but `initWidths(panes, widths)` — a
// distinct ctor_fn the table's one-ctor-per-spec shape can't express alongside the plain `init` — landed
// 01M1SZMYSK as the hand export `prism_statusbar_new_widths` beside the mechanical entry.
public sealed partial class StatusBar
{
    /// <summary>Explicit per-pane widths in abstract layout units (columns in a terminal, average-character widths
    /// in a native window; NOT pixels). 0xFFFF (`PRISM_PANE_FIT`) sizes that pane to its current text. A widths entry
    /// shorter than `panes`, or an empty array, falls back to equal-share for the unspecified tail; the last pane
    /// always fills the remainder.</summary>
    public unsafe StatusBar(PrismTree tree, string[] panes, ushort[] widths) : base(tree, CreateWidths(tree, panes, widths))
    {
    }

    private static unsafe nint CreateWidths(PrismTree tree, string[] panes, ushort[] widths)
    {
        tree.CheckThread();
        ArgumentNullException.ThrowIfNull(panes);
        ArgumentNullException.ThrowIfNull(widths);
        var handles = new global::System.Collections.Generic.List<GCHandle>(); // qualified: Prism.Controls.List (01M1SZMYSK) collides with the bare name
        try
        {
            var ptrs = new byte*[panes.Length];
            var lens = new nuint[panes.Length];
            for (int i = 0; i < panes.Length; i++)
            {
                DescMarshal.PinUtf8(panes[i], handles, out ptrs[i], out lens[i]);
            }
            fixed (byte** ptrsPtr = ptrs)
            fixed (nuint* lensPtr = lens)
            fixed (ushort* widthsPtr = widths)
            {
                return PrismTree.CheckHandle(
                    tree,
                    NativeMethods.prism_statusbar_new_widths(tree.Handle, ptrsPtr, lensPtr, (nuint)panes.Length, widthsPtr, (nuint)widths.Length),
                    nameof(NativeMethods.prism_statusbar_new_widths));
            }
        }
        finally
        {
            DescMarshal.FreeAll(handles);
        }
    }
}
