using System.Text;
using Prism.Native;
using Prism.Signals;

namespace Prism.Controls;

// HAND ADAPTER (class B, 01M1ST0DP) from src/cabi/spec.zig's FROZEN textinput entry — TextInputTyped(256),
// the barrel default. A fixed-capacity inline single-line editable text field with real key-handling
// (insert/delete/caret/selection/clipboard) -- not table-mechanical.
public sealed class TextInput : Control, IStrChanged, IStrSubmit
{
    private StringSignal? _bound;
    private Action<TextInput, string>? _changed;
    private Action<TextInput, string>? _submitted;
    private bool _changeRegistered;
    private bool _submitRegistered;

    public StringSignal? BoundSignal => _bound;

    public TextInput(PrismTree tree) : base(tree, Create(tree))
    {
    }

    private static nint Create(PrismTree tree)
    {
        tree.CheckThread();
        return PrismTree.CheckHandle(tree, NativeMethods.prism_textinput_new(tree.Handle), nameof(NativeMethods.prism_textinput_new));
    }

    /// <summary>Getter copies the borrowed native (ptr, len) to a managed string immediately. The setter
    /// is PRISM_ERR_ARG (thrown) for a value longer than the inline 256-byte capacity — the native side
    /// refuses rather than silently truncating (c-abi.md §7).</summary>
    public unsafe string Text
    {
        get
        {
            Tree.CheckThread();
            byte* ptr;
            nuint len;
            PrismException.ThrowIfError(NativeMethods.prism_textinput_get_text(Handle, &ptr, &len));
            return len == 0 ? string.Empty : Encoding.UTF8.GetString(ptr, (int)len);
        }
        set
        {
            Tree.CheckThread();
            var bytes = Encoding.UTF8.GetBytes(value);
            fixed (byte* p = bytes)
            {
                int status = NativeMethods.prism_textinput_set_text(Handle, p, (nuint)bytes.Length);
                Tree.RethrowIfParked(); // setting text can fire Changed: rethrow a parked exception before the status
                PrismException.ThrowIfError(status);
            }
        }
    }

    /// <summary>Passphrase mode: every face shows one '*' per grapheme cluster instead of the real text.</summary>
    public bool Mask
    {
        set { Tree.CheckThread(); PrismException.ThrowIfError(NativeMethods.prism_textinput_set_mask(Handle, (byte)(value ? 1 : 0))); }
    }

    public bool Multiline
    {
        set { Tree.CheckThread(); PrismException.ThrowIfError(NativeMethods.prism_textinput_set_multiline(Handle, (byte)(value ? 1 : 0))); }
    }

    public Color Foreground
    {
        set { Tree.CheckThread(); PrismException.ThrowIfError(NativeMethods.prism_textinput_set_fg(Handle, (byte)value)); }
    }

    /// <summary>OUTBOUND: the control WRITES this signal on every edit. Named `BindOutput`, not bare
    /// `Bind` (N5, 01M1TAHM6C), matching the mechanical generator's uniform `Bind&lt;Suffix&gt;` rule.</summary>
    public void BindOutput(StringSignal signal)
    {
        Tree.CheckThread();
        ArgumentNullException.ThrowIfNull(signal);
        // BUG-1 (01M1TAHM6C): managed twin of the native cross-tree check.
        if (!ReferenceEquals(signal.Tree, Tree)) throw new ArgumentException("signal belongs to a different PrismTree", nameof(signal));
        PrismException.ThrowIfError(NativeMethods.prism_textinput_bind_output(Handle, signal.Handle));
        _bound = signal;
    }

    public void UnbindOutput()
    {
        Tree.CheckThread();
        PrismException.ThrowIfError(NativeMethods.prism_textinput_unbind_output(Handle));
        _bound = null;
    }

    /// <summary>Fires on every edit, carrying the current text.</summary>
    public event Action<TextInput, string>? Changed
    {
        add { EnsureChangeRegistered(); _changed += value; }
        remove => _changed -= value;
    }

    /// <summary>Single-line mode: Enter fires this (consuming the key) and carries the typed text;
    /// unset, Enter passes through to the host.</summary>
    public event Action<TextInput, string>? Submitted
    {
        add { EnsureSubmitRegistered(); _submitted += value; }
        remove => _submitted -= value;
    }

    private unsafe void EnsureChangeRegistered()
    {
        if (_changeRegistered) return;
        Tree.CheckThread();
        PrismException.ThrowIfError(NativeMethods.prism_textinput_on_change(Handle, Trampolines.StrChangedFn));
        _changeRegistered = true;
    }

    private unsafe void EnsureSubmitRegistered()
    {
        if (_submitRegistered) return;
        Tree.CheckThread();
        PrismException.ThrowIfError(NativeMethods.prism_textinput_on_submit(Handle, Trampolines.StrSubmitFn));
        _submitRegistered = true;
    }

    void IStrChanged.RaiseStrChanged(string value) => _changed?.Invoke(this, value);
    void IStrSubmit.RaiseStrSubmit(string value) => _submitted?.Invoke(this, value);
}
