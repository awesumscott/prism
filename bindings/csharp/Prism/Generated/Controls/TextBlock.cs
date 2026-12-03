using System.Text;
using Prism.Native;
using Prism.Signals;

namespace Prism.Controls;

// GENERATED (c-abi.md §12) from src/cabi/spec.zig's FROZEN textblock entry — regenerated
// symbol-for-symbol; edit tools/frozen/textblock.ctrl.cs.txt, not this file.
/// <summary>A label. Text is either set directly or bound to a StringSignal (Bind); binding to any other
/// signal kind is a compile-time impossibility — Bind's parameter type IS StringSignal, there is no
/// overload for Byte/UInt/FloatSignal (c-abi.md §6: a control's bindX names its T).</summary>
public sealed class TextBlock : Control
{
    private StringSignal? _bound;

    /// <summary>The signal currently bound via Bind, or null. Exposed for tests/introspection.</summary>
    public StringSignal? BoundSignal => _bound;

    public unsafe TextBlock(PrismTree tree, string text) : base(tree, Create(tree, text))
    {
    }

    private static unsafe nint Create(PrismTree tree, string text)
    {
        tree.CheckThread();
        var bytes = Encoding.UTF8.GetBytes(text);
        fixed (byte* p = bytes)
        {
            return PrismTree.CheckHandle(tree, NativeMethods.prism_textblock_new(tree.Handle, p, (nuint)bytes.Length), nameof(NativeMethods.prism_textblock_new));
        }
    }

    /// <summary>prism_textblock_set_fg.</summary>
    public Color Foreground
    {
        set { Tree.CheckThread(); PrismException.ThrowIfError(NativeMethods.prism_textblock_set_fg(Handle, (byte)value)); }
    }

    /// <summary>prism_textblock_set_wrap: word-wrap to the arranged width (off: one row, clipped).</summary>
    public bool Wrap
    {
        set { Tree.CheckThread(); PrismException.ThrowIfError(NativeMethods.prism_textblock_set_wrap(Handle, value ? (byte)1 : (byte)0)); }
    }

    /// <summary>Getter copies the borrowed native (ptr, len) to a managed string immediately (c-abi.md
    /// §3: an "out" string is valid only until the next mutation of the same owner).</summary>
    public unsafe string Text
    {
        get
        {
            Tree.CheckThread();
            byte* ptr;
            nuint len;
            PrismException.ThrowIfError(NativeMethods.prism_textblock_get_text(Handle, &ptr, &len));
            return len == 0 ? string.Empty : Encoding.UTF8.GetString(ptr, (int)len);
        }
        set
        {
            Tree.CheckThread();
            var bytes = Encoding.UTF8.GetBytes(value);
            fixed (byte* p = bytes)
            {
                PrismException.ThrowIfError(NativeMethods.prism_textblock_set_text(Handle, p, (nuint)bytes.Length));
            }
        }
    }

    /// <summary>N5 (01M1TAHM6C): named `BindText`, not bare `Bind`, matching the mechanical generator's
    /// uniform `Bind&lt;Suffix&gt;` rule (emitCsBind's own doc comment).</summary>
    public void BindText(StringSignal signal)
    {
        Tree.CheckThread();
        ArgumentNullException.ThrowIfNull(signal);
        // BUG-1 (01M1TAHM6C): managed twin of the native cross-tree check.
        if (!ReferenceEquals(signal.Tree, Tree)) throw new ArgumentException("signal belongs to a different PrismTree", nameof(signal));
        PrismException.ThrowIfError(NativeMethods.prism_textblock_bind_text(Handle, signal.Handle));
        _bound = signal;
    }

    public void UnbindText()
    {
        Tree.CheckThread();
        PrismException.ThrowIfError(NativeMethods.prism_textblock_unbind_text(Handle));
        _bound = null;
    }
}
