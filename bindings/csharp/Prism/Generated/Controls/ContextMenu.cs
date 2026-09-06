using System.Runtime.InteropServices;
using Prism.Native;

namespace Prism.Controls;

/// <summary>A `ContextMenu` entry — {label, cap, isSeparator}. TOP LEVEL ONLY: submenu cascade is not
/// wired (see tools/frozen/contextmenu.zig.txt's header comment).</summary>
public readonly record struct MenuItem(string Label, ushort Cap = 0, bool IsSeparator = false)
{
    public static MenuItem Separator() => new(string.Empty, 0, true);
}

// HAND ADAPTER (class C, 01M1SZMYSK) from src/cabi/spec.zig's FROZEN contextmenu entry.
public sealed class ContextMenu : Control, IIndexInvoked
{
    private Action<ContextMenu, uint>? _invoked;
    private bool _registered;

    public unsafe ContextMenu(PrismTree tree, MenuItem[] items) : base(tree, Create(tree, items))
    {
    }

    private static unsafe nint Create(PrismTree tree, MenuItem[] items)
    {
        tree.CheckThread();
        ArgumentNullException.ThrowIfNull(items);
        var handles = new global::System.Collections.Generic.List<GCHandle>(); // qualified: Prism.Controls.List collides with the bare name
        try
        {
            var descs = new NativeMethods.PrismMenuItemDesc[items.Length];
            for (int i = 0; i < items.Length; i++)
            {
                DescMarshal.PinUtf8(items[i].Label, handles, out var labelPtr, out var labelLen);
                descs[i] = new NativeMethods.PrismMenuItemDesc
                {
                    label_ptr = labelPtr,
                    label_len = labelLen,
                    cap = items[i].Cap,
                    is_separator = (byte)(items[i].IsSeparator ? 1 : 0),
                };
            }
            fixed (NativeMethods.PrismMenuItemDesc* descsPtr = descs)
            {
                return PrismTree.CheckHandle(
                    tree,
                    NativeMethods.prism_contextmenu_new(tree.Handle, descsPtr, (nuint)items.Length),
                    nameof(NativeMethods.prism_contextmenu_new));
            }
        }
        finally
        {
            DescMarshal.FreeAll(handles);
        }
    }

    /// <summary>Move the highlight by `delta` (+1 down, -1 up; wraps, skips separators).</summary>
    public void Move(int delta)
    {
        Tree.CheckThread();
        PrismException.ThrowIfError(NativeMethods.prism_contextmenu_move(Handle, delta));
    }

    /// <summary>Activate the highlighted row under `caps` (empty = PUBLIC only). Returns whether a
    /// cap-satisfying, selectable leaf's action fired (also reported via <see cref="Invoked"/>).</summary>
    public unsafe bool Activate(ushort[]? caps = null)
    {
        Tree.CheckThread();
        caps ??= Array.Empty<ushort>();
        byte fired;
        fixed (ushort* p = caps)
        {
            PrismException.ThrowIfError(NativeMethods.prism_contextmenu_activate(Handle, p, (nuint)caps.Length, &fired));
        }
        return fired != 0;
    }

    public unsafe uint Highlight
    {
        get
        {
            Tree.CheckThread();
            uint v;
            PrismException.ThrowIfError(NativeMethods.prism_contextmenu_highlight(Handle, &v));
            return v;
        }
    }

    public event Action<ContextMenu, uint>? Invoked
    {
        add
        {
            EnsureRegistered();
            _invoked += value;
        }
        remove => _invoked -= value;
    }

    private unsafe void EnsureRegistered()
    {
        if (_registered) return;
        Tree.CheckThread();
        PrismException.ThrowIfError(NativeMethods.prism_contextmenu_on_invoke(Handle, Trampolines.IndexFn));
        _registered = true;
    }

    void IIndexInvoked.RaiseIndexInvoked(uint index) => _invoked?.Invoke(this, index);
}
