using System.Text;
using Prism.Native;

namespace Prism.Signals;

/// <summary>A tree-owned string Signal (destroyed with the tree — no separate free). Getter copies the
/// borrowed native (ptr, len) to a managed string immediately (c-abi.md §3).</summary>
public sealed class StringSignal
{
    internal nint Handle { get; }
    public PrismTree Tree { get; }

    public unsafe StringSignal(PrismTree tree, string initial)
    {
        Tree = tree ?? throw new ArgumentNullException(nameof(tree));
        tree.CheckThread(); // the constructor is a native call: right thread, live tree, before it
        var bytes = Encoding.UTF8.GetBytes(initial);
        fixed (byte* p = bytes)
        {
            Handle = PrismTree.CheckHandle(tree, NativeMethods.prism_signal_str_new(tree.Handle, p, (nuint)bytes.Length), nameof(NativeMethods.prism_signal_str_new));
        }
    }

    public unsafe string Value
    {
        get
        {
            Tree.CheckThread();
            byte* ptr;
            nuint len;
            PrismException.ThrowIfError(NativeMethods.prism_signal_str_get(Handle, &ptr, &len));
            return len == 0 ? string.Empty : Encoding.UTF8.GetString(ptr, (int)len);
        }
        set
        {
            Tree.CheckThread();
            var bytes = Encoding.UTF8.GetBytes(value);
            fixed (byte* p = bytes)
            {
                PrismException.ThrowIfError(NativeMethods.prism_signal_str_set(Handle, p, (nuint)bytes.Length));
            }
        }
    }
}
