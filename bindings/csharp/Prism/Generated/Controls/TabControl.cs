using System.Runtime.InteropServices;
using Prism.Native;
using Prism.Signals;

namespace Prism.Controls;

public readonly record struct TabPage(string Title, Control Content);

// GENERATED (c-abi.md §12) from src/cabi/spec.zig's tabcontrol entry.
// TabControl also carries a HAND export beside this mechanical entry (spec.zig's module doc
// comment) -- see bindings/csharp/Prism/Controls/TabControl.Extra.cs for that half.
public sealed partial class TabControl : Control
{
    private UIntSignal? _bound;

    public UIntSignal? BoundSignal => _bound;

    public unsafe TabControl(PrismTree tree, TabPage[] pages) : base(tree, Create(tree, pages))
    {
    }

    private static unsafe nint Create(PrismTree tree, TabPage[] pages)
    {
        tree.CheckThread();
        var handles = new global::System.Collections.Generic.List<GCHandle>(); // qualified: Prism.Controls.List (01M1SZMYSK) collides with the bare name
        try
        {
        ArgumentNullException.ThrowIfNull(pages);
        var pagesDescs = new PrismTabPage[pages.Length];
        for (int i = 0; i < pages.Length; i++)
        {
            DescMarshal.PinUtf8(pages[i].Title, handles, out var titlePtr, out var titleLen);
            pagesDescs[i] = new PrismTabPage
            {
                title_ptr = titlePtr,
                title_len = titleLen,
                content = pages[i].Content.Handle,
            };
        }
        fixed (PrismTabPage* pagesDescsPtr = pagesDescs)
        {
            return PrismTree.CheckHandle(tree, NativeMethods.prism_tabcontrol_new(tree.Handle, pagesDescsPtr, (nuint)pages.Length), nameof(NativeMethods.prism_tabcontrol_new));
        }
        }
        finally
        {
            DescMarshal.FreeAll(handles);
        }
    }

    public uint Selected
    {
        set
        {
            Tree.CheckThread();
            PrismException.ThrowIfError(NativeMethods.prism_tabcontrol_set_selected(Handle, value));
        }
    }

    public void BindSelected(UIntSignal signal)
    {
        Tree.CheckThread();
        ArgumentNullException.ThrowIfNull(signal);
        // BUG-1 (01M1TAHM6C): the managed twin of the native tree-ownership check -- catch a
        // cross-tree signal here, with a clear message, rather than letting it reach the
        // native PRISM_ERR_ARG as an opaque PrismException.
        if (!ReferenceEquals(signal.Tree, Tree)) throw new ArgumentException("signal belongs to a different PrismTree", nameof(signal));
        PrismException.ThrowIfError(NativeMethods.prism_tabcontrol_bind_selected(Handle, signal.Handle));
        _bound = signal;
    }

    public void UnbindSelected()
    {
        Tree.CheckThread();
        PrismException.ThrowIfError(NativeMethods.prism_tabcontrol_unbind_selected(Handle));
        _bound = null;
    }

}
