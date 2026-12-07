using System.Runtime.InteropServices;
using Prism.Native;

namespace Prism.Controls;

/// <summary>A `Breadcrumb` segment — {label, cap}. Mirrors `prism.BreadcrumbSegment`'s `{label, action}`,
/// with `action.cap` surfaced directly (the segment carries no wireable handler — see
/// tools/frozen/breadcrumb.zig.txt's header comment).</summary>
public readonly record struct Segment(string Label, ushort Cap = 0);

// HAND ADAPTER (class C, 01M1SZMYSK) from src/cabi/spec.zig's FROZEN breadcrumb entry — Breadcrumb has
// no on_keystroke/on_pointer/widget of its own; navigation is host-driven via Activate.
public sealed class Breadcrumb : Control, IIndexInvoked
{
    private Action<Breadcrumb, uint>? _invoked;
    private bool _registered;

    public unsafe Breadcrumb(PrismTree tree, Segment[] segments) : base(tree, Create(tree, segments))
    {
    }

    private static unsafe nint Create(PrismTree tree, Segment[] segments)
    {
        tree.CheckThread();
        ArgumentNullException.ThrowIfNull(segments);
        var handles = new global::System.Collections.Generic.List<GCHandle>(); // qualified: Prism.Controls.List collides with the bare name
        try
        {
            var descs = new PrismSegmentDesc[segments.Length];
            for (int i = 0; i < segments.Length; i++)
            {
                DescMarshal.PinUtf8(segments[i].Label, handles, out var labelPtr, out var labelLen);
                descs[i] = new PrismSegmentDesc { label_ptr = labelPtr, label_len = labelLen, cap = segments[i].Cap };
            }
            fixed (PrismSegmentDesc* descsPtr = descs)
            {
                return PrismTree.CheckHandle(
                    tree,
                    NativeMethods.prism_breadcrumb_new(tree.Handle, descsPtr, (nuint)segments.Length),
                    nameof(NativeMethods.prism_breadcrumb_new));
            }
        }
        finally
        {
            DescMarshal.FreeAll(handles);
        }
    }

    /// <summary>Navigate to segment `index`, cap-checked against `caps` (empty = PUBLIC only). Fires
    /// <see cref="Invoked"/> on success.</summary>
    public unsafe void Activate(uint index, ushort[]? caps = null)
    {
        Tree.CheckThread();
        caps ??= Array.Empty<ushort>();
        int status;
        fixed (ushort* p = caps)
        {
            status = NativeMethods.prism_breadcrumb_activate(Handle, index, p, (nuint)caps.Length);
        }
        Tree.RethrowIfParked(); // a handler fires inside the call: rethrow a parked exception before the status
        PrismException.ThrowIfError(status);
    }

    public event Action<Breadcrumb, uint>? Invoked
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
        PrismException.ThrowIfError(NativeMethods.prism_breadcrumb_on_invoke(Handle, Trampolines.IndexFn));
        _registered = true;
    }

    void IIndexInvoked.RaiseIndexInvoked(uint index) => _invoked?.Invoke(this, index);
}
