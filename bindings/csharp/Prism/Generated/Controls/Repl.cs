using System.Text;
using Prism.Native;
using Prism.Signals;

namespace Prism.Controls;

// HAND ADAPTER (class B, 01M1ST0DP) from src/cabi/spec.zig's FROZEN repl entry — ReplTyped(64, 256, 256,
// 50, 256), the barrel default. Wraps a Console ring + submitted-command history. OMITTED (see the
// generator task's report, and tools/frozen/repl.zig.txt's header comment): on_eval (returns data -- no
// callback shape in prism_c.h expresses that) and the popup-completion seam (Class C's CompletionPopup).
public sealed class Repl : Control
{
    private StringSignal? _bound;

    public StringSignal? BoundSignal => _bound;

    public Repl(PrismTree tree) : base(tree, Create(tree))
    {
    }

    private static nint Create(PrismTree tree)
    {
        return PrismTree.CheckHandle(tree, NativeMethods.prism_repl_new(tree.Handle), nameof(NativeMethods.prism_repl_new));
    }

    public unsafe void Append(string text)
    {
        Tree.CheckThread();
        var bytes = Encoding.UTF8.GetBytes(text);
        fixed (byte* p = bytes)
        {
            PrismException.ThrowIfError(NativeMethods.prism_repl_append(Handle, p, (nuint)bytes.Length));
        }
    }

    public unsafe void AppendLine(string text)
    {
        Tree.CheckThread();
        var bytes = Encoding.UTF8.GetBytes(text);
        fixed (byte* p = bytes)
        {
            PrismException.ThrowIfError(NativeMethods.prism_repl_appendline(Handle, p, (nuint)bytes.Length));
        }
    }

    public unsafe int LineCount
    {
        get
        {
            Tree.CheckThread();
            uint count;
            PrismException.ThrowIfError(NativeMethods.prism_repl_line_count(Handle, &count));
            return (int)count;
        }
    }

    public unsafe string Prompt
    {
        set
        {
            Tree.CheckThread();
            var bytes = Encoding.UTF8.GetBytes(value);
            fixed (byte* p = bytes)
            {
                PrismException.ThrowIfError(NativeMethods.prism_repl_set_prompt(Handle, p, (nuint)bytes.Length));
            }
        }
    }

    public unsafe int HistoryCount
    {
        get
        {
            Tree.CheckThread();
            uint count;
            PrismException.ThrowIfError(NativeMethods.prism_repl_hist_count(Handle, &count));
            return (int)count;
        }
    }

    /// <summary>Oldest = 0 .. HistoryCount - 1.</summary>
    public unsafe string GetHistory(int index)
    {
        Tree.CheckThread();
        byte* ptr;
        nuint len;
        PrismException.ThrowIfError(NativeMethods.prism_repl_get_hist(Handle, (uint)index, &ptr, &len));
        return len == 0 ? string.Empty : Encoding.UTF8.GetString(ptr, (int)len);
    }

    /// <summary>OUTBOUND: set to the last submitted command.</summary>
    public void Bind(StringSignal signal)
    {
        Tree.CheckThread();
        ArgumentNullException.ThrowIfNull(signal);
        PrismException.ThrowIfError(NativeMethods.prism_repl_bind_output(Handle, signal.Handle));
        _bound = signal;
    }

    public void Unbind()
    {
        Tree.CheckThread();
        PrismException.ThrowIfError(NativeMethods.prism_repl_unbind_output(Handle));
        _bound = null;
    }
}
