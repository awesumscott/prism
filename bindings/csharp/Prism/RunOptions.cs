using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using Prism.Native;

namespace Prism;

/// <summary>Managed mirror of prism_c.h's PrismRunOptions; PrismTree.Run marshals this into the native
/// struct (Native/NativeMethods.cs's PrismRunOptions) field-for-field.</summary>
public sealed class RunOptions
{
    public RunMode Mode { get; init; } = RunMode.Terminal;

    /// <summary>Non-terminal modes: the cell grid / initial window size. Ignored in Terminal mode.</summary>
    public ushort Width { get; init; }
    public ushort Height { get; init; }

    /// <summary>Window title (Native and Window modes). Ignored in Terminal mode.</summary>
    public string Title { get; init; } = string.Empty;

    /// <summary>Terminal: an arrow goes to the focused control's on_keystroke alone (no text-caret or radio-group rule) and a decline is dropped. No arrow moves focus.</summary>
    public bool RawArrows { get; init; }

    /// <summary>Terminal: raw bytes that quit the loop. Null (the default) ⇒ the native default, { 0x03 }
    /// (Ctrl-C). A non-null array — even empty — overrides that default entirely (empty means no
    /// byte-driven quit key at all; a lone unclaimed Escape still quits in every mode).</summary>
    public byte[]? QuitKeys { get; init; }

    /// <summary>Per-iteration hook (prism_tick_fn). May be null.</summary>
    public Action? OnTick { get; init; }

    /// <summary>Builds the native struct. The caller pins <paramref name="titleBytes"/> and (when non-empty)
    /// <see cref="QuitKeys"/> and passes their pointers; the pointers must stay pinned across the native
    /// call. <paramref name="stackByte"/> gives an EMPTY <see cref="QuitKeys"/> a non-null pointer:
    /// `fixed` on an empty array yields NULL, which the native side reads as "no override" and re-enables
    /// Ctrl-C, the opposite of what an empty set means. Length 0 with a non-null pointer is the override.</summary>
    internal unsafe PrismRunOptions ToNative(Span<byte> stackByte, byte* titlePtr, int titleLength, byte* quitKeysPtr, nint tickUser)
    {
        var quitKeys = QuitKeys;
        var opts = default(PrismRunOptions);
        opts.StructSize = (uint)sizeof(PrismRunOptions);
        opts.Mode = (byte)Mode;
        opts.Width = Width;
        opts.Height = Height;
        opts.RawArrows = (byte)(RawArrows ? 1 : 0);
        opts.QuitKeysPtr = quitKeys is null ? null
            : quitKeys.Length == 0 ? (byte*)Unsafe.AsPointer(ref MemoryMarshal.GetReference(stackByte))
            : quitKeysPtr;
        opts.QuitKeysLen = (nuint)(quitKeys?.Length ?? 0);
        opts.TitlePtr = titlePtr;
        opts.TitleLen = (nuint)titleLength;
        opts.OnTick = OnTick is null ? null : Trampolines.TickFn;
        opts.TickUser = tickUser;
        return opts;
    }
}
