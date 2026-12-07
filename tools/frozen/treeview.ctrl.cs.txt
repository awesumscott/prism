using System.Runtime.InteropServices;
using Prism.Native;

namespace Prism.Controls;

/// <summary>A `TreeView` node — recursive, mirroring `prism.TreeNode`. Flattened to the wire's
/// pre-order, depth-tagged `PrismTreeNodeDesc` array by <see cref="TreeView"/>'s constructor.</summary>
public sealed record TreeNode(string Label, TreeNode[]? Children = null, bool Expanded = false);

// HAND ADAPTER (class C, 01M1SZMYSK) from src/cabi/spec.zig's FROZEN treeview entry — `[]TreeNode` is
// recursive and `init` needs an allocator, neither of which any ArgKind expresses. See
// tools/frozen/treeview.zig.txt's header comment for the flatten/rebuild shape.
public sealed class TreeView : Control, IRowContext
{
    private Action<TreeView, int?, ushort, ushort>? _context;

    public unsafe TreeView(PrismTree tree, TreeNode[] roots) : base(tree, Create(tree, roots))
    {
    }

    private static unsafe nint Create(PrismTree tree, TreeNode[] roots)
    {
        tree.CheckThread();
        ArgumentNullException.ThrowIfNull(roots);
        // Qualified throughout this file: Prism.Controls.List (this same batch, 01M1SZMYSK) collides
        // with the bare `List<T>` name.
        var flat = new global::System.Collections.Generic.List<(TreeNode Node, byte Depth)>();
        Flatten(roots, 0, flat);
        var handles = new global::System.Collections.Generic.List<GCHandle>();
        try
        {
            var descs = new PrismTreeNodeDesc[flat.Count];
            for (int i = 0; i < flat.Count; i++)
            {
                DescMarshal.PinUtf8(flat[i].Node.Label, handles, out var labelPtr, out var labelLen);
                descs[i] = new PrismTreeNodeDesc
                {
                    label_ptr = labelPtr,
                    label_len = labelLen,
                    depth = flat[i].Depth,
                    expanded = (byte)(flat[i].Node.Expanded ? 1 : 0),
                };
            }
            fixed (PrismTreeNodeDesc* descsPtr = descs)
            {
                return PrismTree.CheckHandle(
                    tree,
                    NativeMethods.prism_treeview_new(tree.Handle, descsPtr, (nuint)flat.Count),
                    nameof(NativeMethods.prism_treeview_new));
            }
        }
        finally
        {
            DescMarshal.FreeAll(handles);
        }
    }

    private static void Flatten(TreeNode[] nodes, byte depth, global::System.Collections.Generic.List<(TreeNode, byte)> into)
    {
        foreach (var n in nodes)
        {
            // N6 (01M1TAHM6C): `TreeNode` is a `record` (a REFERENCE type), so `nodes` can hold a null
            // element (e.g. `new TreeNode[3]` left un-populated) -- `n.Children` below would NRE with no
            // indication of which element was the culprit.
            ArgumentNullException.ThrowIfNull(n);
            into.Add((n, depth));
            // N6: `checked` -- a tree deeper than 255 levels would otherwise silently WRAP the depth byte
            // to 0, making a deeply nested node look like a new ROOT to the native depth-stack parse.
            if (n.Children is { Length: > 0 } kids) Flatten(kids, checked((byte)(depth + 1)), into);
        }
    }

    /// <summary>Set the selection cursor to a visible-row index. Throws <see cref="PrismException"/> (invalid argument) if out of range.</summary>
    public void SetCursor(uint rowIndex)
    {
        Tree.CheckThread();
        PrismException.ThrowIfError(NativeMethods.prism_treeview_set_cursor(Handle, rowIndex));
    }

    public unsafe int RowCount
    {
        get
        {
            Tree.CheckThread();
            uint count;
            PrismException.ThrowIfError(NativeMethods.prism_treeview_row_count(Handle, &count));
            return (int)count;
        }
    }

    /// <summary>Route one key through the control's own on_keystroke (Up/Down/Left/Right/Enter/Space); <paramref name="key"/> is a keystroke (<see cref="Key"/> constants or a character). Returns
    /// whether it was consumed.</summary>
    public unsafe bool SendKey(uint key)
    {
        Tree.CheckThread();
        byte consumed;
        PrismException.ThrowIfError(NativeMethods.prism_treeview_key(Handle, key, &consumed));
        return consumed != 0;
    }

    /// <summary>Raised when the user asks for the tree's context menu: a right-click or the Menu key / Shift+F10
    /// (ABI minor 11). <c>row</c> is the VISIBLE row asked about (the index <see cref="SetCursor"/> and
    /// <see cref="RowCount"/> use), or null for the blank area below the rows or an empty tree; the tree has already
    /// moved its cursor there. <c>x</c>, <c>y</c> are a point in the root's layout space (cells, surface pixels, or
    /// window client pixels natively) that <see cref="ContextMenu.Open"/> takes as it is. With no handler the
    /// request is not taken and the platform keeps its default.</summary>
    public event Action<TreeView, int?, ushort, ushort>? Context
    {
        add
        {
            Tree.CheckThread();
            var first = _context is null;
            _context += value;
            if (first) SetContextHook(true);
        }
        remove
        {
            Tree.CheckThread();
            _context -= value;
            if (_context is null) SetContextHook(false);
        }
    }

    private unsafe void SetContextHook(bool on) =>
        PrismException.ThrowIfError(NativeMethods.prism_treeview_on_context(Handle, on ? Trampolines.RowContextFn : null));

    void IRowContext.RaiseContext(int? row, ushort x, ushort y) => _context?.Invoke(this, row, x, y);
}
