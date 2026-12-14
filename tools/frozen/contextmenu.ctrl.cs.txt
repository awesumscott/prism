using System.Runtime.InteropServices;
using Prism.Native;

namespace Prism.Controls;

/// <summary>A `ContextMenu` entry — {label, cap, isSeparator, id}, optionally a BRANCH carrying its own
/// submenu (01M28J4MT). Flattened to the wire's pre-order, depth-tagged `PrismMenuItemDesc` array by
/// <see cref="ContextMenu"/>'s constructor, exactly as `TreeView.Flatten` flattens `TreeNode`.
/// <see cref="Id"/> is the row's author-assigned automation id (01M296ERP) — REQUIRED for this row's
/// verb (invoke/open-submenu) to reach the semantic wire at all (the id authoring gate, c-abi.md §9b);
/// empty (the default, same as <see cref="Separator"/>'s implicit one) withholds it exactly like any
/// other id-less actable control.</summary>
public sealed record MenuItem(string Label, ushort Cap = 0, bool IsSeparator = false, MenuItem[]? Children = null, string Id = "")
{
    public static MenuItem Separator() => new(string.Empty, 0, true);
}

// HAND ADAPTER (class C, 01M1SZMYSK; submenu cascade 01M28J4MT) from src/cabi/spec.zig's FROZEN
// contextmenu entry.
public sealed class ContextMenu : Control, IIndexInvoked
{
    private Action<ContextMenu, uint>? _invoked;
    private bool _registered;
    // Keyed by native handle -- "the child's handle is the same on every open of that branch, so a
    // binding adopts it once" (c-abi.md §9b): OpenSubmenu must return the SAME managed wrapper for the
    // same branch, or a second adoption would re-register Control's GCHandle/user-pointer machinery for
    // no reason and leak the first wrapper's registration.
    private readonly Dictionary<nint, ContextMenu> _children = new();

    public unsafe ContextMenu(PrismTree tree, MenuItem[] items) : base(tree, Create(tree, items))
    {
    }

    /// <summary>Adopts an EXISTING native handle (a cascade child returned by <see cref="OpenSubmenu"/>)
    /// rather than calling prism_contextmenu_new — internal because a caller never has a bare handle of
    /// its own to adopt.</summary>
    private ContextMenu(PrismTree tree, nint handle) : base(tree, handle)
    {
    }

    private static unsafe nint Create(PrismTree tree, MenuItem[] items)
    {
        tree.CheckThread();
        ArgumentNullException.ThrowIfNull(items);
        // Qualified: Prism.Controls.List (01M1SZMYSK, same batch) collides with the bare `List<T>` name.
        var flat = new global::System.Collections.Generic.List<(MenuItem Item, byte Depth)>();
        Flatten(items, 0, flat);
        var handles = new global::System.Collections.Generic.List<GCHandle>();
        try
        {
            var descs = new PrismMenuItemDesc[flat.Count];
            for (int i = 0; i < flat.Count; i++)
            {
                DescMarshal.PinUtf8(flat[i].Item.Label, handles, out var labelPtr, out var labelLen);
                DescMarshal.PinUtf8(flat[i].Item.Id, handles, out var idPtr, out var idLen);
                descs[i] = new PrismMenuItemDesc
                {
                    label_ptr = labelPtr,
                    label_len = labelLen,
                    cap = flat[i].Item.Cap,
                    is_separator = (byte)(flat[i].Item.IsSeparator ? 1 : 0),
                    depth = flat[i].Depth,
                    id_ptr = idPtr,
                    id_len = idLen,
                };
            }
            fixed (PrismMenuItemDesc* descsPtr = descs)
            {
                return PrismTree.CheckHandle(
                    tree,
                    NativeMethods.prism_contextmenu_new(tree.Handle, descsPtr, (nuint)flat.Count),
                    nameof(NativeMethods.prism_contextmenu_new));
            }
        }
        finally
        {
            DescMarshal.FreeAll(handles);
        }
    }

    private static void Flatten(MenuItem[] items, byte depth, global::System.Collections.Generic.List<(MenuItem, byte)> into)
    {
        foreach (var it in items)
        {
            ArgumentNullException.ThrowIfNull(it); // MenuItem is a `record` (reference type) — see TreeNode.Flatten's N6
            into.Add((it, depth));
            // `checked`: a menu nested deeper than 255 levels would otherwise silently WRAP the depth
            // byte to 0, making a deeply nested branch look like a new root to the native §3a parse.
            if (it.Children is { Length: > 0 } kids) Flatten(kids, checked((byte)(depth + 1)), into);
        }
    }

    /// <summary>Push this ROOT menu at (ax, ay) — the library sizes it. Requires a completed
    /// PrismTree.Layout/Frame.</summary>
    public void Open(ushort ax, ushort ay)
    {
        Tree.CheckThread();
        PrismException.ThrowIfError(NativeMethods.prism_contextmenu_open(Handle, ax, ay));
    }

    /// <summary>Open the highlighted branch's child, returning the SAME wrapper on every open of that
    /// branch. Opening a different branch first closes whatever cascade this menu had open.</summary>
    public unsafe ContextMenu OpenSubmenu(ushort[]? caps = null)
    {
        Tree.CheckThread();
        caps ??= Array.Empty<ushort>();
        nint handle;
        fixed (ushort* p = caps)
        {
            handle = NativeMethods.prism_contextmenu_open_submenu(Handle, p, (nuint)caps.Length);
        }
        handle = PrismTree.CheckHandle(Tree, handle, nameof(NativeMethods.prism_contextmenu_open_submenu));
        if (_children.TryGetValue(handle, out var cached)) return cached;
        var child = new ContextMenu(Tree, handle);
        _children[handle] = child;
        return child;
    }

    /// <summary>Close the cascade opened from this menu (its open child and everything that child
    /// opened). A no-op if nothing is open.</summary>
    public void CloseSubmenu()
    {
        Tree.CheckThread();
        PrismException.ThrowIfError(NativeMethods.prism_contextmenu_close_submenu(Handle));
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
        int status;
        fixed (ushort* p = caps)
        {
            status = NativeMethods.prism_contextmenu_activate(Handle, p, (nuint)caps.Length, &fired);
        }
        Tree.RethrowIfParked(); // a handler fires inside the call: rethrow a parked exception before the status
        PrismException.ThrowIfError(status);
        return fired != 0;
    }

    /// <summary>The highlighted row, or <c>uint.MaxValue</c> when nothing is (a menu opened without the keyboard).</summary>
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
