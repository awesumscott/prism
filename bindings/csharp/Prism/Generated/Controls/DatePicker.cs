using Prism.Native;

namespace Prism.Controls;

// GENERATED (c-abi.md §12) from src/cabi/spec.zig's datepicker entry.
public sealed class DatePicker : Control
{
    public DatePicker(PrismTree tree, ushort year, byte month, byte day) : base(tree, Create(tree, year, month, day))
    {
    }

    private static nint Create(PrismTree tree, ushort year, byte month, byte day)
    {
        tree.CheckThread();
        return PrismTree.CheckHandle(tree, NativeMethods.prism_datepicker_new(tree.Handle, year, month, day), nameof(NativeMethods.prism_datepicker_new));
    }

}
