using Prism.Native;

namespace Prism.Controls;

public sealed class Border : Control
{
    public Border(PrismTree tree, Control child)
        : base(tree, NativeMethods.prism_border_new(tree.Handle, (child ?? throw new ArgumentNullException(nameof(child))).Handle))
    {
    }
}
