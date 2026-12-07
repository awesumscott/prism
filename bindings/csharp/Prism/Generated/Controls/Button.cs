using System.Text;
using Prism.Native;

namespace Prism.Controls;

// GENERATED (c-abi.md §12) from src/cabi/spec.zig's FROZEN button entry — regenerated
// symbol-for-symbol; edit tools/frozen/button.ctrl.cs.txt, not this file.
public sealed class Button : Control
{
    private Action<Button>? _clicked;
    private bool _registered;

    public unsafe Button(PrismTree tree, string text) : base(tree, Create(tree, text))
    {
    }

    private static unsafe nint Create(PrismTree tree, string text)
    {
        tree.CheckThread();
        var bytes = Encoding.UTF8.GetBytes(text);
        fixed (byte* p = bytes)
        {
            return PrismTree.CheckHandle(tree, NativeMethods.prism_button_new(tree.Handle, p, (nuint)bytes.Length), nameof(NativeMethods.prism_button_new));
        }
    }

    /// <summary>Registers prism_button_on_click lazily on first subscribe (c-abi.md's convenience verb
    /// == PRISM_VERB_INVOKE at PRISM_CAP_PUBLIC). An exception thrown inside a handler is parked by the
    /// trampoline and surfaces from whatever managed call re-entered native code (Invoke, Frame, SendKey,
    /// Run) — never from this `+=`.</summary>
    public event Action<Button>? Clicked
    {
        add
        {
            EnsureRegistered();
            _clicked += value;
        }
        remove => _clicked -= value;
    }

    private unsafe void EnsureRegistered()
    {
        if (_registered) return;
        Tree.CheckThread();
        int slot = RegisterActionSlot(c => _clicked?.Invoke((Button)c));
        int status = NativeMethods.prism_button_on_click(Handle, Trampolines.ActionFnFor(slot));
        if (status < 0)
        {
            ReleaseActionSlot(slot); // the native call refused (e.g. PRISM_ERR_FULL): don't keep the slot for a callback never wired
            PrismException.ThrowIfError(status);
        }
        _registered = true;
    }
}
