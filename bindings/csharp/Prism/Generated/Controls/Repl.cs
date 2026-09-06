using System.Text;
using Prism.Native;
using Prism.Signals;

namespace Prism.Controls;

// HAND ADAPTER (class B, 01M1ST0DP) from src/cabi/spec.zig's FROZEN repl entry — ReplTyped(64, 256, 256,
// 50, 256), the barrel default. Wraps a Console ring + submitted-command history. `on_eval` landed
// 01M1SZMYSK (the out-buffer prism_eval_fn convention). STILL OMITTED: the popup-completion seam (needs
// an OverlayLayer C ABI surface that doesn't exist) — see tools/frozen/repl.zig.txt's header comment.
public sealed class Repl : Control, IEval
{
    private StringSignal? _bound;
    private Func<string, string?>? _eval;
    private bool _evalRegistered;

    public StringSignal? BoundSignal => _bound;

    public Repl(PrismTree tree) : base(tree, Create(tree))
    {
    }

    private static nint Create(PrismTree tree)
    {
        tree.CheckThread();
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

    /// <summary>OUTBOUND: set to the last submitted command. Named `BindOutput`, not bare `Bind`
    /// (N5, 01M1TAHM6C), matching the mechanical generator's uniform `Bind&lt;Suffix&gt;` rule.</summary>
    public void BindOutput(StringSignal signal)
    {
        Tree.CheckThread();
        ArgumentNullException.ThrowIfNull(signal);
        // BUG-1 (01M1TAHM6C): managed twin of the native cross-tree check.
        if (!ReferenceEquals(signal.Tree, Tree)) throw new ArgumentException("signal belongs to a different PrismTree", nameof(signal));
        PrismException.ThrowIfError(NativeMethods.prism_repl_bind_output(Handle, signal.Handle));
        _bound = signal;
    }

    public void UnbindOutput()
    {
        Tree.CheckThread();
        PrismException.ThrowIfError(NativeMethods.prism_repl_unbind_output(Handle));
        _bound = null;
    }

    /// <summary>Fires on each submitted command; the returned string (if any) is appended to the
    /// scrollback as a separate line. Set to `null` to disable.</summary>
    public Func<string, string?>? OnEval
    {
        get => _eval;
        set
        {
            EnsureEvalRegistered();
            _eval = value;
        }
    }

    private unsafe void EnsureEvalRegistered()
    {
        if (_evalRegistered) return;
        Tree.CheckThread();
        PrismException.ThrowIfError(NativeMethods.prism_repl_on_eval(Handle, Trampolines.EvalFn));
        _evalRegistered = true;
    }

    string? IEval.RaiseEval(string command) => _eval?.Invoke(command);
}
