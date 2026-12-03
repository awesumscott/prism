using System.Runtime.InteropServices;
using Prism.Native;

namespace Prism.Controls;

public readonly record struct RichTextRun(string Text, Color Fg = Color.Default, Color Bg = Color.Default);

// GENERATED (c-abi.md §12) from src/cabi/spec.zig's richtext entry.
public sealed class RichText : Control
{
    public unsafe RichText(PrismTree tree, RichTextRun[] runs) : base(tree, Create(tree, runs))
    {
    }

    private static unsafe nint Create(PrismTree tree, RichTextRun[] runs)
    {
        tree.CheckThread();
        var handles = new global::System.Collections.Generic.List<GCHandle>(); // qualified: Prism.Controls.List (01M1SZMYSK) collides with the bare name
        try
        {
        ArgumentNullException.ThrowIfNull(runs);
        var runsDescs = new PrismRichTextRun[runs.Length];
        for (int i = 0; i < runs.Length; i++)
        {
            DescMarshal.PinUtf8(runs[i].Text, handles, out var textPtr, out var textLen);
            runsDescs[i] = new PrismRichTextRun
            {
                text_ptr = textPtr,
                text_len = textLen,
                fg = (byte)runs[i].Fg,
                bg = (byte)runs[i].Bg,
            };
        }
        fixed (PrismRichTextRun* runsDescsPtr = runsDescs)
        {
            return PrismTree.CheckHandle(tree, NativeMethods.prism_richtext_new(tree.Handle, runsDescsPtr, (nuint)runs.Length), nameof(NativeMethods.prism_richtext_new));
        }
        }
        finally
        {
            DescMarshal.FreeAll(handles);
        }
    }

    public bool Wrap
    {
        set
        {
            Tree.CheckThread();
            PrismException.ThrowIfError(NativeMethods.prism_richtext_set_wrap(Handle, value ? (byte)1 : (byte)0));
        }
    }

}
