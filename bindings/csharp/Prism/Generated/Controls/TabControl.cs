using System.Runtime.InteropServices;
using Prism.Native;
using Prism.Signals;

namespace Prism.Controls;

/// <summary>A `TabControl` page — {title, content}. Mirrors `prism.TabPage`. `Content` must already
/// belong to the same tree and not be parented elsewhere (the native ctor parents it, exactly like a
/// scalar `.child` ctor arg — c-abi.md §2).</summary>
public readonly record struct Page(string Title, Control Content);

// GENERATED (c-abi.md §12) from src/cabi/spec.zig's tabcontrol entry (01M1ST0DX). Modeled as ONE
// items_struct descriptor array (not the task hypothesis's parallel titles/children arrays) — see
// spec.zig's comment on this entry for why. No on_change: TabControl has no such field in the source.
public sealed class TabControl : Control
{
    private UIntSignal? _bound;

    public UIntSignal? BoundSignal => _bound;

    public unsafe TabControl(PrismTree tree, Page[] pages) : base(tree, Create(tree, pages))
    {
    }

    private static unsafe nint Create(PrismTree tree, Page[] pages)
    {
        var handles = new global::System.Collections.Generic.List<GCHandle>(); // qualified: Prism.Controls.List (01M1SZMYSK) collides with the bare name
        try
        {
            var descs = new PrismTabPage[pages.Length];
            for (int i = 0; i < pages.Length; i++)
            {
                DescMarshal.PinUtf8(pages[i].Title, handles, out var titlePtr, out var titleLen);
                descs[i] = new PrismTabPage
                {
                    title_ptr = titlePtr,
                    title_len = titleLen,
                    content = pages[i].Content.Handle,
                };
            }
            fixed (PrismTabPage* descsPtr = descs)
            {
                return PrismTree.CheckHandle(
                    tree,
                    NativeMethods.prism_tabcontrol_new(tree.Handle, descsPtr, (nuint)pages.Length),
                    nameof(NativeMethods.prism_tabcontrol_new));
            }
        }
        finally
        {
            DescMarshal.FreeAll(handles);
        }
    }

    /// <summary>Switch the selected page directly. PRISM_ERR_STATE while <see cref="Bind"/> is bound (R5).</summary>
    public uint Selected
    {
        set
        {
            Tree.CheckThread();
            PrismException.ThrowIfError(NativeMethods.prism_tabcontrol_set_selected(Handle, value));
        }
    }

    public void Bind(UIntSignal signal)
    {
        Tree.CheckThread();
        ArgumentNullException.ThrowIfNull(signal);
        PrismException.ThrowIfError(NativeMethods.prism_tabcontrol_bind_selected(Handle, signal.Handle));
        _bound = signal;
    }

    public void Unbind()
    {
        Tree.CheckThread();
        PrismException.ThrowIfError(NativeMethods.prism_tabcontrol_unbind_selected(Handle));
        _bound = null;
    }
}
