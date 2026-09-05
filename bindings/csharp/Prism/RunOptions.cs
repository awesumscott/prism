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

    /// <summary>Per-iteration hook (prism_tick_fn). May be null.</summary>
    public Action? OnTick { get; init; }
}
