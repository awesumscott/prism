using Prism.Native;

namespace Prism.Controls;

// HAND HALF of TabControl (A1, ABI 5.3): the selected tab's own style, a hand export beside the mechanical entry.
public sealed partial class TabControl
{
    /// <summary>The selected tab's cell in the strip: <paramref name="foreground"/> inks its label in place of the accent,
    /// <paramref name="background"/> fills it. <see cref="Color.Default"/> leaves a field unset. The other tabs and the
    /// page keep the control's style.</summary>
    public void SetSelectedTabStyle(Color foreground = Color.Default, Color background = Color.Default)
    {
        Tree.CheckThread();
        PrismException.ThrowIfError(NativeMethods.prism_tabcontrol_set_selected_tab_style(Handle, (byte)foreground, (byte)background));
    }
}
