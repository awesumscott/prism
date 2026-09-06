using System.Runtime.InteropServices;
using Prism.Native;

namespace Prism.Controls;

// GENERATED (c-abi.md §12) from src/cabi/spec.zig's completionpopup entry (01M1ST0DX). `on_accept`
// landed 01M1SZMYSK: its real signature is ctx-first with no PrismControl* (unlike prism_str_fn's own
// shape), but the WIRE callback `prism_completionpopup_on_accept` registers is a plain prism_str_fn
// (cabi.zig's dedicated `onAcceptTrampoline` bridges the difference on the native side) — so the
// existing `IStrChanged`/`Trampolines.StrChangedFn` machinery is reused verbatim, no new C# trampoline.
public sealed class CompletionPopup : Control, IStrChanged
{
    private Action<CompletionPopup, string>? _accepted;
    private bool _registered;

    public unsafe CompletionPopup(PrismTree tree, string[] candidates) : base(tree, Create(tree, candidates))
    {
    }

    private static unsafe nint Create(PrismTree tree, string[] candidates)
    {
        var handles = new global::System.Collections.Generic.List<GCHandle>(); // qualified: Prism.Controls.List (01M1SZMYSK) collides with the bare name
        try
        {
            var ptrs = new byte*[candidates.Length];
            var lens = new nuint[candidates.Length];
            for (int i = 0; i < candidates.Length; i++)
            {
                DescMarshal.PinUtf8(candidates[i], handles, out ptrs[i], out lens[i]);
            }
            fixed (byte** ptrsPtr = ptrs)
            fixed (nuint* lensPtr = lens)
            {
                return PrismTree.CheckHandle(
                    tree,
                    NativeMethods.prism_completionpopup_new(tree.Handle, ptrsPtr, lensPtr, (nuint)candidates.Length),
                    nameof(NativeMethods.prism_completionpopup_new));
            }
        }
        finally
        {
            DescMarshal.FreeAll(handles);
        }
    }

    /// <summary>Fires with the chosen candidate string when the user accepts (Enter/Space on a
    /// selection).</summary>
    public event Action<CompletionPopup, string>? Accepted
    {
        add
        {
            EnsureRegistered();
            _accepted += value;
        }
        remove => _accepted -= value;
    }

    private unsafe void EnsureRegistered()
    {
        if (_registered) return;
        Tree.CheckThread();
        PrismException.ThrowIfError(NativeMethods.prism_completionpopup_on_accept(Handle, Trampolines.StrChangedFn));
        _registered = true;
    }

    void IStrChanged.RaiseStrChanged(string value) => _accepted?.Invoke(this, value);
}
