using Prism.Native;

namespace Prism.Controls;

// HAND ADAPTER (class D, 01M1ST0E4) from src/cabi/spec.zig's FROZEN scrollviewer entry. Wraps a single
// child that may be larger than the viewport; clips to its own rect.
public sealed class ScrollViewer : Control
{
    public ScrollViewer(PrismTree tree, Control child)
        : base(tree, Create(tree, child))
    {
    }

    private static nint Create(PrismTree tree, Control child)
    {
        tree.CheckThread();
        ArgumentNullException.ThrowIfNull(child);
        return PrismTree.CheckHandle(tree, NativeMethods.prism_scrollviewer_new(tree.Handle, child.Handle), nameof(NativeMethods.prism_scrollviewer_new));
    }

    public void SetScroll(ushort x, ushort y)
    {
        Tree.CheckThread();
        PrismException.ThrowIfError(NativeMethods.prism_scrollviewer_set_scroll(Handle, x, y));
    }

    public void EnsureVisible(ushort y, ushort h)
    {
        Tree.CheckThread();
        PrismException.ThrowIfError(NativeMethods.prism_scrollviewer_ensure_visible(Handle, y, h));
    }

    public bool ShowScrollbar
    {
        set { Tree.CheckThread(); PrismException.ThrowIfError(NativeMethods.prism_scrollviewer_set_show_scrollbar(Handle, (byte)(value ? 1 : 0))); }
    }
}
