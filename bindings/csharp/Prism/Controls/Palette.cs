namespace Prism.Controls;

/// <summary>The eight colour tokens a <see cref="Themed"/> scope replaces (prism_color_token order). An outer theme's
/// non-colour fields are kept.</summary>
public readonly record struct Palette(Color Bg, Color Fg, Color Accent, Color Danger, Color Hover, Color Border, Color BevelLight, Color BevelDark)
{
    internal unsafe void CopyTo(byte* dst)
    {
        dst[0] = (byte)Bg;
        dst[1] = (byte)Fg;
        dst[2] = (byte)Accent;
        dst[3] = (byte)Danger;
        dst[4] = (byte)Hover;
        dst[5] = (byte)Border;
        dst[6] = (byte)BevelLight;
        dst[7] = (byte)BevelDark;
    }
}
