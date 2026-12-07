using System.Text;
using Prism.Native;
using Prism.Signals;

namespace Prism.Controls;

// HAND ADAPTER (class B, 01M1ST0DP; popup-completion seam 01M28J4W2, suffix seam 01M28K4A8) from
// src/cabi/spec.zig's FROZEN repl entry — ReplTyped(64, 256, 256, 50, 256), the barrel default. Wraps a
// Console ring + submitted-command history. `on_eval` landed 01M1SZMYSK (the out-buffer prism_eval_fn
// convention) — see tools/frozen/repl.zig.txt's header comment for the popup/suffix seams.
public sealed class Repl : Control, IEval, ICandidates, IComplete
{
    private StringSignal? _bound;
    private Func<string, string?>? _eval;
    private bool _evalRegistered;
    private Func<string, IEnumerable<string>?>? _candidates;
    private bool _candidatesRegistered;
    private CompletionPopup? _popup;
    private Func<string, string?>? _complete;
    private bool _completeRegistered;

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

    /// <summary>Fires on Tab with a prefix, returning candidate strings shown in a REPL-owned popup (or
    /// `null`/empty for none). Set to `null` to disable.</summary>
    public Func<string, IEnumerable<string>?>? OnCandidates
    {
        get => _candidates;
        set
        {
            if (value is null)
            {
                UnwireCandidates();
                return;
            }
            EnsureCandidatesRegistered();
            _candidates = value;
        }
    }

    /// <summary>The REPL-owned popup, adopted on the first <see cref="OnCandidates"/> registration; null
    /// while unwired.</summary>
    public CompletionPopup? Popup => _popup;

    private unsafe void EnsureCandidatesRegistered()
    {
        if (_candidatesRegistered) return;
        Tree.CheckThread();
        PrismException.ThrowIfError(NativeMethods.prism_repl_on_candidates(Handle, Trampolines.CandidatesFn));
        _candidatesRegistered = true;
        // Re-wiring after a null keeps the popup the first registration adopted: the native side reuses
        // its one Repl-owned popup, and a second wrapper over the same handle must not exist.
        if (_popup is not null) return;
        // "adopts prism_repl_popup's handle on first set" (c-abi.md §9b) — before anything else can
        // surface this native handle and get a SEPARATE managed wrapper for the same popup.
        var popupHandle = PrismTree.CheckHandle(Tree, NativeMethods.prism_repl_popup(Handle), nameof(NativeMethods.prism_repl_popup));
        _popup = CompletionPopup.AdoptReplOwned(Tree, popupHandle);
    }

    /// <summary>Unwires the popup seam natively (Tab is no longer consumed, so <see cref="OnComplete"/>
    /// fires again) and keeps <see cref="Popup"/>: the native popup is reused if the seam is wired again.</summary>
    private unsafe void UnwireCandidates()
    {
        Tree.CheckThread();
        if (_candidatesRegistered)
        {
            PrismException.ThrowIfError(NativeMethods.prism_repl_on_candidates(Handle, null));
            _candidatesRegistered = false;
        }
        _candidates = null;
    }

    IEnumerable<string>? ICandidates.RaiseCandidates(string prefix) => _candidates?.Invoke(prefix);

    /// <summary>Suffix completion (seam 1): fires on Tab with a prefix, returning a suffix to append
    /// inline (or `null`/empty for none). Fires only while the popup seam (<see cref="OnCandidates"/>) is
    /// unwired — the native side gives the popup seam priority when both are set. Set to `null` to
    /// disable.</summary>
    public Func<string, string?>? OnComplete
    {
        get => _complete;
        set
        {
            EnsureCompleteRegistered();
            _complete = value;
        }
    }

    private unsafe void EnsureCompleteRegistered()
    {
        if (_completeRegistered) return;
        Tree.CheckThread();
        PrismException.ThrowIfError(NativeMethods.prism_repl_on_complete(Handle, Trampolines.CompleteFn));
        _completeRegistered = true;
    }

    string? IComplete.RaiseComplete(string prefix) => _complete?.Invoke(prefix);

    /// <summary>Route one key through the control's OWN on_keystroke directly (mirrors <see
    /// cref="TreeView.SendKey"/>) — PrismTree.SendKey's generic FocusRing routing hard-codes Tab/Shift-Tab
    /// as focus-cycle keys and never reaches a focused control at all, so driving either completion seam
    /// without a real terminal loop needs this. <paramref name="key"/> is a keystroke (<see cref="Key"/> constants or a character). Returns whether the key was consumed.</summary>
    public unsafe bool SendKey(uint key)
    {
        Tree.CheckThread();
        byte consumed;
        var status = NativeMethods.prism_repl_key(Handle, key, &consumed);
        Tree.RethrowIfParked(); // a handler fires inside the call: rethrow a parked exception before the status
        PrismException.ThrowIfError(status);
        return consumed != 0;
    }
}
