using System.Text;
using Prism.Native;

namespace Prism.Controls;

// HAND ADAPTER (class B, 01M1ST0DP) from src/cabi/spec.zig's FROZEN console entry — ConsoleTyped(64, 256,
// 256), the barrel default. A scrollback ring + an editable input line. OMITTED: the fg/prompt_fg color
// overrides (cosmetic, no consumer today) -- see the generator task's report.
public sealed class Console : Control, IStrSubmit
{
    private Action<Console, string>? _submitted;
    private bool _registered;

    public Console(PrismTree tree) : base(tree, Create(tree))
    {
    }

    private static nint Create(PrismTree tree)
    {
        tree.CheckThread();
        return PrismTree.CheckHandle(tree, NativeMethods.prism_console_new(tree.Handle), nameof(NativeMethods.prism_console_new));
    }

    /// <summary>Appends to the current partial line (no newline).</summary>
    public unsafe void Append(string text)
    {
        Tree.CheckThread();
        var bytes = Encoding.UTF8.GetBytes(text);
        fixed (byte* p = bytes)
        {
            PrismException.ThrowIfError(NativeMethods.prism_console_append(Handle, p, (nuint)bytes.Length));
        }
    }

    /// <summary>Writes a complete standalone line.</summary>
    public unsafe void AppendLine(string text)
    {
        Tree.CheckThread();
        var bytes = Encoding.UTF8.GetBytes(text);
        fixed (byte* p = bytes)
        {
            PrismException.ThrowIfError(NativeMethods.prism_console_appendline(Handle, p, (nuint)bytes.Length));
        }
    }

    /// <summary>Commits whatever Append has accumulated in the partial head line, without writing more
    /// text (AppendLine cannot be used to CONTINUE a partial line -- it always flushes an existing
    /// partial as its OWN line first).</summary>
    public void Flush()
    {
        Tree.CheckThread();
        PrismException.ThrowIfError(NativeMethods.prism_console_flush(Handle));
    }

    public unsafe int LineCount
    {
        get
        {
            Tree.CheckThread();
            uint count;
            PrismException.ThrowIfError(NativeMethods.prism_console_line_count(Handle, &count));
            return (int)count;
        }
    }

    /// <summary>Oldest = 0 .. LineCount - 1. Copies to a managed string immediately.</summary>
    public unsafe string GetLine(int index)
    {
        Tree.CheckThread();
        byte* ptr;
        nuint len;
        PrismException.ThrowIfError(NativeMethods.prism_console_get_line(Handle, (uint)index, &ptr, &len));
        return len == 0 ? string.Empty : Encoding.UTF8.GetString(ptr, (int)len);
    }

    public void ScrollUp(int n)
    {
        Tree.CheckThread();
        PrismException.ThrowIfError(NativeMethods.prism_console_scroll_up(Handle, (uint)n));
    }

    public void ScrollDown(int n)
    {
        Tree.CheckThread();
        PrismException.ThrowIfError(NativeMethods.prism_console_scroll_down(Handle, (uint)n));
    }

    public unsafe string Prompt
    {
        set
        {
            Tree.CheckThread();
            var bytes = Encoding.UTF8.GetBytes(value);
            fixed (byte* p = bytes)
            {
                PrismException.ThrowIfError(NativeMethods.prism_console_set_prompt(Handle, p, (nuint)bytes.Length));
            }
        }
    }

    /// <summary>Enter on the input line: fires with the submitted text, then the input clears.</summary>
    public event Action<Console, string>? Submitted
    {
        add { EnsureRegistered(); _submitted += value; }
        remove => _submitted -= value;
    }

    private unsafe void EnsureRegistered()
    {
        if (_registered) return;
        Tree.CheckThread();
        PrismException.ThrowIfError(NativeMethods.prism_console_on_submit(Handle, Trampolines.StrSubmitFn));
        _registered = true;
    }

    void IStrSubmit.RaiseStrSubmit(string value) => _submitted?.Invoke(this, value);
}
