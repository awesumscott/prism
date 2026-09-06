using System.Runtime.InteropServices;
using Prism.Native;

namespace Prism.Controls;

/// <summary>One styled span of a `RichText` — {text, fg, bg}. Mirrors `prism.RichTextRun`.</summary>
public readonly record struct Run(string Text, Color Fg = Color.Default, Color Bg = Color.Default);

// GENERATED (c-abi.md §12) from src/cabi/spec.zig's richtext entry (01M1ST0DX). Ctor only — RichText
// has no setter/bind/callback in the source.
public sealed class RichText : Control
{
    public unsafe RichText(PrismTree tree, Run[] runs) : base(tree, Create(tree, runs))
    {
    }

    private static unsafe nint Create(PrismTree tree, Run[] runs)
    {
        var handles = new global::System.Collections.Generic.List<GCHandle>(); // qualified: Prism.Controls.List (01M1SZMYSK) collides with the bare name
        try
        {
            var descs = new PrismRichTextRun[runs.Length];
            for (int i = 0; i < runs.Length; i++)
            {
                DescMarshal.PinUtf8(runs[i].Text, handles, out var textPtr, out var textLen);
                descs[i] = new PrismRichTextRun
                {
                    text_ptr = textPtr,
                    text_len = textLen,
                    fg = (byte)runs[i].Fg,
                    bg = (byte)runs[i].Bg,
                };
            }
            fixed (PrismRichTextRun* descsPtr = descs)
            {
                return PrismTree.CheckHandle(
                    tree,
                    NativeMethods.prism_richtext_new(tree.Handle, descsPtr, (nuint)runs.Length),
                    nameof(NativeMethods.prism_richtext_new));
            }
        }
        finally
        {
            DescMarshal.FreeAll(handles);
        }
    }
}
