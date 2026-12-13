using System.Runtime.InteropServices;
using Prism.Native;

namespace Prism.Controls;

// HAND HALF of Image (01M8QEP4D) — Image's spec.zig entry is mechanical (the alt-text ctor lives in
// Generated/Controls/Image.cs); the borrowed pixel source is a hand export pair (prism_image_set_pixels /
// prism_image_clear_pixels, c-abi.md §9e) because the buffer's lifetime is the caller's, not the table's.
public sealed partial class Image
{
    private PinnedPixels? _pinned;

    /// <summary>Show a host-owned <paramref name="width"/> x <paramref name="height"/> buffer
    /// (0x00RRGGBB, row-major) in this image. prism BORROWS the memory, so it is pinned here and stays
    /// pinned until the returned <see cref="PinnedPixels"/> is disposed, this method is called again, or
    /// the tree is disposed — dispose it to unbind. Rewrite the array in place and call this again with
    /// it (or the same instance) to repaint. Throws <see cref="PrismStatus.Arg"/> when width or height is
    /// zero or the array is shorter than width * height; the previous source stays.</summary>
    public unsafe PinnedPixels BindPixels(uint[] pixels, ushort width, ushort height)
    {
        Tree.CheckThread();
        ArgumentNullException.ThrowIfNull(pixels);
        var pin = GCHandle.Alloc(pixels, GCHandleType.Pinned);
        int status;
        try
        {
            status = NativeMethods.prism_image_set_pixels(Handle, (uint*)pin.AddrOfPinnedObject(), (nuint)pixels.Length, width, height);
        }
        catch
        {
            pin.Free();
            throw;
        }

        if (status != 0)
        {
            pin.Free();
            PrismException.ThrowIfError(status);
        }

        // The native side now references the new buffer; the old pin has nothing left to protect.
        _pinned?.Release(unbind: false);
        var pinned = new PinnedPixels(this, pin);
        Tree.TrackPin(pinned);
        return _pinned = pinned;
    }

    /// <summary>Drop the pixel source; the image returns to its placeholder and any pin is released.</summary>
    public void ClearPixels()
    {
        Tree.CheckThread();
        PrismException.ThrowIfError(NativeMethods.prism_image_clear_pixels(Handle));
        _pinned?.Release(unbind: false);
        _pinned = null;
    }

    internal void Unpinned(PinnedPixels p)
    {
        if (ReferenceEquals(_pinned, p)) _pinned = null;
        Tree.UntrackPin(p);
    }

    /// <summary>The pin behind <see cref="BindPixels"/>: keeps the host's array at a fixed address for as
    /// long as prism borrows it. Dispose unbinds the image (unless a later bind replaced this one or the
    /// tree is already gone) and unpins. Safe to dispose after the tree.</summary>
    public sealed class PinnedPixels : IDisposable
    {
        private readonly Image _image;
        private GCHandle _pin;

        /// <summary>True until the array is unpinned (by Dispose, a later bind, ClearPixels or the tree's
        /// Dispose).</summary>
        public bool IsPinned => _pin.IsAllocated;

        internal PinnedPixels(Image image, GCHandle pin)
        {
            _image = image;
            _pin = pin;
        }

        internal void Release(bool unbind)
        {
            if (!_pin.IsAllocated) return;
            // If the unbind call throws, the pin is KEPT (nothing below runs): the native side may still point at the buffer.
            if (unbind && !_image.Tree.IsDisposed)
            {
                _image.Tree.CheckThread();
                PrismException.ThrowIfError(NativeMethods.prism_image_clear_pixels(_image.Handle));
            }

            _pin.Free();
            _image.Unpinned(this);
        }

        public void Dispose() => Release(unbind: true);
    }
}
