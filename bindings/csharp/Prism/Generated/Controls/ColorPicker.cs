using Prism.Native;

namespace Prism.Controls;

// GENERATED (c-abi.md §12) from src/cabi/spec.zig's colorpicker entry. No setter: setSelected(Color)
// takes a checked-enum value, which no SetterKind expresses (see spec.zig's SetterKind doc comment) —
// left out rather than widening the vocabulary.
public sealed class ColorPicker : Control, IColorChanged
{
    private Action<ColorPicker, Color>? _changed;
    private bool _registered;

    public ColorPicker(PrismTree tree, Color selected) : base(tree, Create(tree, selected))
    {
    }

    private static nint Create(PrismTree tree, Color selected)
    {
        return PrismTree.CheckHandle(tree, NativeMethods.prism_colorpicker_new(tree.Handle, (byte)selected), nameof(NativeMethods.prism_colorpicker_new));
    }

    public event Action<ColorPicker, Color>? Changed
    {
        add
        {
            EnsureRegistered();
            _changed += value;
        }
        remove => _changed -= value;
    }

    private unsafe void EnsureRegistered()
    {
        if (_registered) return;
        Tree.CheckThread();
        PrismException.ThrowIfError(NativeMethods.prism_colorpicker_on_change(Handle, Trampolines.ColorFn));
        _registered = true;
    }

    void IColorChanged.RaiseChanged(Color value) => _changed?.Invoke(this, value);
}
