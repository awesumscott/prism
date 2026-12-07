namespace Prism;

/// <summary>Managed mirror of prism_c.h's PrismRunOptions; PrismTree.Run marshals this into the native
/// struct (Native/NativeMethods.cs's PrismRunOptions) field-for-field.</summary>
public sealed class RunOptions
{
    public RunMode Mode { get; init; } = RunMode.Terminal;

    /// <summary>Non-terminal modes: the cell grid / initial window size. Ignored in Terminal mode.</summary>
    public ushort Width { get; init; }
    public ushort Height { get; init; }

    /// <summary>Native mode window title. Ignored in Terminal mode.</summary>
    public string Title { get; init; } = string.Empty;

    /// <summary>Terminal: an arrow never moves focus: it goes to the focused control's on_keystroke and a decline is dropped.</summary>
    public bool RawArrows { get; init; }

    /// <summary>Terminal: raw bytes that quit the loop. Null (the default) ⇒ the native default, { 0x03 }
    /// (Ctrl-C). A non-null array — even empty — overrides that default entirely (empty means no
    /// byte-driven quit key at all; a lone unclaimed Escape still quits in every mode).</summary>
    public byte[]? QuitKeys { get; init; }

    /// <summary>Per-iteration hook (prism_tick_fn). May be null.</summary>
    public Action? OnTick { get; init; }
}
