namespace Prism;

/// <summary>A BORROWED view of the truecolor surface prism last painted (c-abi.md §9c, the host-embed
/// pixel seam) — what <see cref="PrismTree.Pixels"/> hands back so a WinForms/WPF/Avalonia host can blit
/// prism content into a window IT owns.
///
/// <para>The memory is the tree's, not the CLR's: it is valid until the next <see
/// cref="PrismTree.LayoutPixels"/> (which reallocates on a size change) or <see
/// cref="PrismTree.Dispose"/>, and <see cref="PrismTree.FramePixels"/> repaints it IN PLACE — so the
/// pointer survives a frame and the contents do not. Take it, blit or <see cref="CopyTo"/> it, drop it;
/// never cache one across a resize. It is a readonly ref struct precisely so the compiler refuses to let
/// one be stored in a field or captured by a lambda that would outlive that window.</para>
///
/// <para>Format: one <see cref="uint"/> per pixel, 0x00RRGGBB (the high byte is zero, not alpha) —
/// byte-compatible with WPF's <c>PixelFormats.Bgr32</c>, WinForms' <c>PixelFormat.Format32bppRgb</c> and
/// Avalonia's <c>PixelFormat.Bgra8888</c> on a little-endian machine, which is why a host normally needs
/// no per-pixel conversion at all. <see cref="Stride"/> is in PIXELS, not bytes: a host API that wants a
/// byte stride multiplies by 4.</para></summary>
public readonly ref struct PixelBuffer
{
    private readonly nint _data;
    private readonly PrismTree _tree;
    private readonly int _generation;

    internal PixelBuffer(PrismTree tree, int generation, nint data, int width, int height, int stride)
    {
        _tree = tree;
        _generation = generation;
        _data = data;
        Width = width;
        Height = height;
        Stride = stride;
    }

    /// <summary>The first pixel, as a raw native pointer — for a host API that takes one directly
    /// (<c>WriteableBitmap.WritePixels(Int32Rect, IntPtr, int, int)</c>, a locked
    /// <c>BitmapData.Scan0</c> memcpy). Byte stride is <see cref="Stride"/> × 4.</summary>
    /// <exception cref="InvalidOperationException">The tree laid its pixels out again or was disposed since
    /// this buffer was taken; the memory behind it is gone.</exception>
    public nint Data
    {
        get
        {
            CheckCurrent();
            return _data;
        }
    }

    /// <summary>Surface width in pixels.</summary>
    public int Width { get; }

    /// <summary>Surface height in pixels.</summary>
    public int Height { get; }

    /// <summary>Pixels per row — equal to <see cref="Width"/> today. It is a separate property because
    /// every host bitmap API takes a stride, and a caller that hardcoded Width would corrupt every row
    /// the day the library pads a surface.</summary>
    public int Stride { get; }

    /// <summary>The whole buffer as a span, <see cref="Stride"/> × <see cref="Height"/> pixels.
    /// Read-only: prism owns these pixels and repaints them on the next frame.</summary>
    public unsafe ReadOnlySpan<uint> AsSpan()
    {
        CheckCurrent();
        return new((void*)_data, Stride * Height);
    }

    /// <summary>Row <paramref name="y"/> as a span of <see cref="Width"/> pixels — the shape a host that
    /// blits row by row into a padded bitmap wants (its own destination stride will differ from ours).</summary>
    public unsafe ReadOnlySpan<uint> Row(int y)
    {
        ArgumentOutOfRangeException.ThrowIfNegative(y);
        ArgumentOutOfRangeException.ThrowIfGreaterThanOrEqual(y, Height);
        CheckCurrent();
        return new((void*)(_data + (nint)y * Stride * sizeof(uint)), Width);
    }

    /// <summary>Copy the whole buffer into managed memory — the safe path for a host that wants to keep
    /// the frame past the borrow window (a cached bitmap, a screenshot, a test assertion).</summary>
    public void CopyTo(Span<uint> destination) => AsSpan().CopyTo(destination);

    /// <summary>The frame as a freshly allocated array, <see cref="Stride"/> × <see cref="Height"/>
    /// long. Allocates: prefer <see cref="CopyTo"/> into a reused buffer on a per-frame path.</summary>
    public uint[] ToArray() => AsSpan().ToArray();

    // The tree bumps its pixel generation on every LayoutPixels (which may reallocate) and on Dispose (which
    // frees); a buffer taken before either points at memory that is gone or reused.
    private void CheckCurrent()
    {
        if (_tree is null || _tree.PixelGeneration != _generation)
        {
            throw new InvalidOperationException(
                "This PixelBuffer is stale: its tree laid pixels out again or was disposed since it was taken. Call Pixels() again.");
        }
    }
}
