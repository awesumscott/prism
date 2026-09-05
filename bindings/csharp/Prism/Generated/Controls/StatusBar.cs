using System.Runtime.InteropServices;
using Prism.Native;

namespace Prism.Controls;

// GENERATED (c-abi.md §12) from src/cabi/spec.zig's statusbar entry (01M1ST0DX). Only the plain
// `init(panes)` shape is wired — `initWidths(panes, widths)` is a distinct ctor_fn the table's
// one-ctor-per-spec shape can't express alongside it (filed, 01M1SZMYSK).
public sealed class StatusBar : Control
{
    public unsafe StatusBar(PrismTree tree, string[] panes) : base(tree, Create(tree, panes))
    {
    }

    private static unsafe nint Create(PrismTree tree, string[] panes)
    {
        var handles = new List<GCHandle>();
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
