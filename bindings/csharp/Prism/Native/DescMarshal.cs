using System.Runtime.InteropServices;
using System.Text;

namespace Prism.Native;

/// <summary>Shared pinning helpers for the wrapper constructors that marshal a descriptor array
/// (ArgKind.items_str/items_struct/items_track, c-abi.md §12 class-C, 01M1ST0DX) — `tools/gen-cabi.zig`
/// emits NativeMethods.Generated.cs's P/Invoke declarations + the `Prism&lt;desc&gt;` mirror structs from
/// spec.zig, AND (BUG-F, 01M1T2JKAH) the per-control wrapper class itself, one file per spec entry under
/// Generated/Controls/ (a FROZEN entry's wrapper is spliced from tools/frozen/&lt;name&gt;.ctrl.cs.txt
/// instead, same as its Zig/header halves). `DescMarshal` stays hand-written shared machinery either
/// way — the generated/frozen callers still route every UTF-8 pin through it. Every UTF-8 string inside a
/// descriptor needs its OWN pin (a managed string's bytes are never contiguous with a sibling's),
/// released only after the native ctor call returns — a single `fixed` cannot span N
/// independently-sized buffers.</summary>
internal static unsafe class DescMarshal
{
    /// <summary>Pin `s`'s UTF-8 bytes, appending the new handle to `handles` (the caller frees every
    /// handle in one `finally` via <see cref="FreeAll"/> after the native call returns). An empty string
    /// needs no pin: `ptr = null, len = 0` matches `cabi.sliceOf`'s own `len == 0` shortcut on the native
    /// side. `out` parameters, not a tuple — a pointer type cannot be a generic type argument (ValueTuple
    /// is generic), so `(byte*, nuint)` does not compile.</summary>
    public static void PinUtf8(string s, List<GCHandle> handles, out byte* ptr, out nuint len)
    {
        var bytes = Encoding.UTF8.GetBytes(s);
        if (bytes.Length == 0)
        {
            ptr = null;
            len = 0;
            return;
        }
        var h = GCHandle.Alloc(bytes, GCHandleType.Pinned);
        handles.Add(h);
        ptr = (byte*)h.AddrOfPinnedObject();
        len = (nuint)bytes.Length;
    }

    /// <summary>`PinUtf8`'s cap-set twin (01M28J533): pin one descriptor's own `ushort[]` cap set — a
    /// `.caps` desc field (spec.zig's `DescFieldKind`), whose first consumer is TableView's per-cell
    /// `invoke_caps`. Same reason as a string's: each cell carries its OWN array, and one `fixed` cannot
    /// span N of them. A null/empty set needs no pin (`ptr = null, len = 0`, matching
    /// `cabi.sliceOfU16`'s `len == 0` shortcut).</summary>
    public static void PinCaps(ushort[]? caps, List<GCHandle> handles, out ushort* ptr, out nuint len)
    {
        if (caps is null || caps.Length == 0)
        {
            ptr = null;
            len = 0;
            return;
        }
        var h = GCHandle.Alloc(caps, GCHandleType.Pinned);
        handles.Add(h);
        ptr = (ushort*)h.AddrOfPinnedObject();
        len = (nuint)caps.Length;
    }

    public static void FreeAll(List<GCHandle> handles)
    {
        foreach (var h in handles)
        {
            if (h.IsAllocated) h.Free();
        }
    }
}
