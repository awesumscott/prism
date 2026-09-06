using System.Text;
using Prism.Native;
using Prism.Signals;

namespace Prism.Controls;

// HAND ADAPTER (class D, 01M1ST0E4) from src/cabi/spec.zig's FROZEN radiobutton entry. `group` is a
// UIntSignal shared by every radio in the group -- construction throws PrismException(ErrKind) if it
// isn't a u32/usize signal.
public sealed class RadioButton : Control, IUInt32Changed
{
    private Action<RadioButton, uint>? _changed;
    private bool _registered;

    public unsafe RadioButton(PrismTree tree, string label, uint index, UIntSignal group) : base(tree, Create(tree, label, index, group))
    {
    }

    private static unsafe nint Create(PrismTree tree, string label, uint index, UIntSignal group)
    {
        tree.CheckThread();
        ArgumentNullException.ThrowIfNull(group);
        // BUG-1 (01M1TAHM6C): managed twin of the native cross-tree check -- `group` is bound at
        // CONSTRUCTION here (RadioButton's own ctor-time signal, unlike every other bind's separate
        // BindX call), so the check belongs in Create rather than a later BindX method.
        if (!ReferenceEquals(group.Tree, tree)) throw new ArgumentException("group belongs to a different PrismTree", nameof(group));
        var bytes = Encoding.UTF8.GetBytes(label);
        fixed (byte* p = bytes)
        {
            return PrismTree.CheckHandle(tree, NativeMethods.prism_radiobutton_new(tree.Handle, p, (nuint)bytes.Length, index, group.Handle), nameof(NativeMethods.prism_radiobutton_new));
        }
    }

    public Color Foreground
    {
        set { Tree.CheckThread(); PrismException.ThrowIfError(NativeMethods.prism_radiobutton_set_fg(Handle, (byte)value)); }
    }

    /// <summary>Fires with the selected index when THIS radio becomes selected (not on deselect).</summary>
    public event Action<RadioButton, uint>? Changed
    {
        add { EnsureRegistered(); _changed += value; }
        remove => _changed -= value;
    }

    private unsafe void EnsureRegistered()
    {
        if (_registered) return;
        Tree.CheckThread();
        PrismException.ThrowIfError(NativeMethods.prism_radiobutton_on_change(Handle, Trampolines.UInt32Fn));
        _registered = true;
    }

    void IUInt32Changed.RaiseChanged(uint value) => _changed?.Invoke(this, value);
}
