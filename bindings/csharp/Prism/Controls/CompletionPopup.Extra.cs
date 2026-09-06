using Prism.Native;

namespace Prism.Controls;

// HAND HALF of CompletionPopup (BUG-F, 01M1T2JKAH) — CompletionPopup's spec.zig entry is mechanical
// (ctor only; the generated half lives in Generated/Controls/CompletionPopup.cs), but `on_accept` landed
// 01M1SZMYSK as a hand export beside it: its real signature is ctx-first with no PrismControl* (unlike
// prism_str_fn's own shape), but the WIRE callback `prism_completionpopup_on_accept` registers is a plain
// prism_str_fn (cabi.zig's dedicated `onAcceptTrampoline` bridges the difference on the native side) —
// so the existing `IStrChanged`/`Trampolines.StrChangedFn` machinery is reused verbatim, no new C#
// trampoline.
public sealed partial class CompletionPopup : IStrChanged
{
    private Action<CompletionPopup, string>? _accepted;
    private bool _acceptedRegistered;

    /// <summary>Fires with the chosen candidate string when the user accepts (Enter/Space on a
    /// selection).</summary>
    public event Action<CompletionPopup, string>? Accepted
    {
        add
        {
            EnsureAcceptedRegistered();
            _accepted += value;
        }
        remove => _accepted -= value;
    }

    private unsafe void EnsureAcceptedRegistered()
    {
        if (_acceptedRegistered) return;
        Tree.CheckThread();
        PrismException.ThrowIfError(NativeMethods.prism_completionpopup_on_accept(Handle, Trampolines.StrChangedFn));
        _acceptedRegistered = true;
    }

    void IStrChanged.RaiseStrChanged(string value) => _accepted?.Invoke(this, value);
}
