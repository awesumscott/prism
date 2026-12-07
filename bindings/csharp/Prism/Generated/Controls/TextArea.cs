using System.Text;
using Prism.Native;
using Prism.Signals;

namespace Prism.Controls;

// HAND ADAPTER (class B, 01M1ST0DP) from src/cabi/spec.zig's FROZEN textarea entry — TextAreaTyped(16, 128),
// the barrel default. A fixed-capacity multi-line editable text field.
public sealed class TextArea : Control
{
    private StringSignal? _bound;
    private Action<TextArea>? _changed;
    private bool _registered;

    public StringSignal? BoundSignal => _bound;

    public TextArea(PrismTree tree) : base(tree, Create(tree))
    {
    }

    private static nint Create(PrismTree tree)
    {
        tree.CheckThread();
        return PrismTree.CheckHandle(tree, NativeMethods.prism_textarea_new(tree.Handle), nameof(NativeMethods.prism_textarea_new));
    }

    /// <summary>'\n'-joined. The setter is PRISM_ERR_ARG for a document that doesn't fit (a line over 128
    /// bytes, or more than 16 lines) -- a rejected set leaves the prior content untouched. The getter
    /// rebuilds its scratch buffer on EVERY call: valid only until the NEXT Text read too, not just a
    /// mutation (narrower than TextBlock's stable-storage contract).</summary>
    public unsafe string Text
    {
        get
        {
            Tree.CheckThread();
            byte* ptr;
            nuint len;
            PrismException.ThrowIfError(NativeMethods.prism_textarea_get_text(Handle, &ptr, &len));
            return len == 0 ? string.Empty : Encoding.UTF8.GetString(ptr, (int)len);
        }
        set
        {
            Tree.CheckThread();
            var bytes = Encoding.UTF8.GetBytes(value);
            fixed (byte* p = bytes)
            {
                int status = NativeMethods.prism_textarea_set_text(Handle, p, (nuint)bytes.Length);
                Tree.RethrowIfParked(); // setting text can fire Changed: rethrow a parked exception before the status
                PrismException.ThrowIfError(status);
            }
        }
    }

    /// <summary>Log stance: window the render to the tail, scroll-to-end on push.</summary>
    public bool FollowTail
    {
        set { Tree.CheckThread(); PrismException.ThrowIfError(NativeMethods.prism_textarea_set_follow_tail(Handle, (byte)(value ? 1 : 0))); }
    }

    public bool ReadOnly
    {
        set { Tree.CheckThread(); PrismException.ThrowIfError(NativeMethods.prism_textarea_set_read_only(Handle, (byte)(value ? 1 : 0))); }
    }

    /// <summary>Named `BindOutput`, not bare `Bind` (N5, 01M1TAHM6C), matching the mechanical
    /// generator's uniform `Bind&lt;Suffix&gt;` rule.</summary>
    public void BindOutput(StringSignal signal)
    {
        Tree.CheckThread();
        ArgumentNullException.ThrowIfNull(signal);
        // BUG-1 (01M1TAHM6C): managed twin of the native cross-tree check.
        if (!ReferenceEquals(signal.Tree, Tree)) throw new ArgumentException("signal belongs to a different PrismTree", nameof(signal));
        PrismException.ThrowIfError(NativeMethods.prism_textarea_bind_output(Handle, signal.Handle));
        _bound = signal;
    }

    public void UnbindOutput()
    {
        Tree.CheckThread();
        PrismException.ThrowIfError(NativeMethods.prism_textarea_unbind_output(Handle));
        _bound = null;
    }

    /// <summary>Fires on every edit -- carries NO value (unlike TextInput's Changed); read the change
    /// back via Text.</summary>
    public event Action<TextArea>? Changed
    {
        add { EnsureRegistered(); _changed += value; }
        remove => _changed -= value;
    }

    private unsafe void EnsureRegistered()
    {
        if (_registered) return;
        Tree.CheckThread();
        PrismException.ThrowIfError(NativeMethods.prism_textarea_on_change(Handle, Trampolines.ActionFnFor(RegisterActionSlot(c => _changed?.Invoke((TextArea)c)))));
        _registered = true;
    }
}
