using System.Text;
using Prism.Native;
using Prism.Signals;

namespace Prism.Controls;

// HAND ADAPTER (class B, 01M1ST0DP) from src/cabi/spec.zig's FROZEN textarea entry — TextAreaTyped(4096),
// the barrel default. A fixed-capacity (4096 UTF-8 bytes) multi-line editable text field.
public sealed class TextArea : Control, IStrChanged
{
    private StringSignal? _bound;
    private Action<TextArea, string>? _changed;
    private bool _changeRegistered;

    public StringSignal? BoundSignal => _bound;

    public TextArea(PrismTree tree) : base(tree, Create(tree))
    {
    }

    private static nint Create(PrismTree tree)
    {
        tree.CheckThread();
        return PrismTree.CheckHandle(tree, NativeMethods.prism_textarea_new(tree.Handle), nameof(NativeMethods.prism_textarea_new));
    }

    /// <summary>'\n'-separated. The setter throws PRISM_ERR_ARG for text over 4096 UTF-8 bytes and leaves
    /// the content untouched. The getter copies the borrowed native (ptr, len) to a managed string immediately.</summary>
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

    /// <summary>Log append: adds a line at the end, dropping the oldest lines when the text would
    /// exceed the 4096-byte capacity. A line longer than the capacity is cut at a character boundary.</summary>
    public unsafe void AppendLine(string line)
    {
        Tree.CheckThread();
        var bytes = Encoding.UTF8.GetBytes(line);
        fixed (byte* p = bytes)
        {
            int status = NativeMethods.prism_textarea_append_line(Handle, p, (nuint)bytes.Length);
            Tree.RethrowIfParked(); // appending can fire Changed: rethrow a parked exception before the status
            PrismException.ThrowIfError(status);
        }
    }

    /// <summary>Log stance: scroll-to-end on push.</summary>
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

    /// <summary>Fires on every change, carrying the current text.</summary>
    public event Action<TextArea, string>? Changed
    {
        add { EnsureChangeRegistered(); _changed += value; }
        remove => _changed -= value;
    }

    private unsafe void EnsureChangeRegistered()
    {
        if (_changeRegistered) return;
        Tree.CheckThread();
        PrismException.ThrowIfError(NativeMethods.prism_textarea_on_change(Handle, Trampolines.StrChangedFn));
        _changeRegistered = true;
    }

    void IStrChanged.RaiseStrChanged(string value) => _changed?.Invoke(this, value);
}
