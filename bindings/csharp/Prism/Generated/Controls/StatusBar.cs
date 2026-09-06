using System.Runtime.InteropServices;
using Prism.Native;

namespace Prism.Controls;

// GENERATED (c-abi.md §12) from src/cabi/spec.zig's statusbar entry (01M1ST0DX). `initWidths(panes,
// widths)` — a distinct ctor_fn from the plain `init(panes)` already tabled — landed 01M1SZMYSK as the
// hand export `prism_statusbar_new_widths`.
public sealed class StatusBar : Control
{
    public unsafe StatusBar(PrismTree tree, string[] panes) : base(tree, Create(tree, panes))
    {
    }

    /// <summary>Explicit per-pane widths (a widths entry shorter than `panes`, or an empty array, falls
    /// back to equal-share for the unspecified tail).</summary>
    public unsafe StatusBar(PrismTree tree, string[] panes, ushort[] widths) : base(tree, CreateWidths(tree, panes, widths))
    {
    }

    private static unsafe nint CreateWidths(PrismTree tree, string[] panes, ushort[] widths)
    {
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

    private static unsafe nint Create(PrismTree tree, string[] panes)
    {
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
            {
                return PrismTree.CheckHandle(
                    tree,
                    NativeMethods.prism_statusbar_new(tree.Handle, ptrsPtr, lensPtr, (nuint)panes.Length),
                    nameof(NativeMethods.prism_statusbar_new));
            }
        }
        finally
        {
            DescMarshal.FreeAll(handles);
        }
    }
}
