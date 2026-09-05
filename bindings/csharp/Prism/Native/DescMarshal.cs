using System.Runtime.InteropServices;
using System.Text;

namespace Prism.Native;

/// <summary>Shared pinning helpers for the hand-written wrapper constructors that marshal a
/// descriptor array (ArgKind.items_str/items_struct/items_track, c-abi.md §12 class-C, 01M1ST0DX) —
/// `tools/gen-cabi.zig` emits NativeMethods.Generated.cs's P/Invoke declarations + the `Prism&lt;desc&gt;`
/// mirror structs from spec.zig, but a per-control wrapper class (like every other control's) is
/// hand-written (Generated/Controls/*.cs is not itself emitted — see the Stepper/ProgressBar wrappers'
/// own "GENERATED (c-abi.md §12) from src/cabi/spec.zig's &lt;ctrl&gt; entry" comment convention, which
/// documents provenance rather than claiming mechanical output). Every UTF-8 string inside a descriptor
/// needs its OWN pin (a managed string's bytes are never contiguous with a sibling's), released only
/// after the native ctor call returns — a single `fixed` cannot span N independently-sized buffers.</summary>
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

    public static void FreeAll(List<GCHandle> handles)
    {
        foreach (var h in handles)
        {
            if (h.IsAllocated) h.Free();
        }
    }
}
