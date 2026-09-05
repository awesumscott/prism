using System.Runtime.ExceptionServices;
using System.Runtime.InteropServices;
using System.Text;
using Prism.Controls;
using Prism.Native;

namespace Prism;

/// <summary>Owns a native PrismTree — every control and signal built against it lives and dies with it.
/// c-abi.md §8: single-threaded, the thread that CREATED the tree is the only one allowed to touch it;
/// every public method here checks that and throws InvalidOperationException otherwise. c-abi.md §4: a
/// managed exception thrown inside a native callback (Button.Clicked, Checkbox.Changed, RunOptions.OnTick)
/// is parked here and rethrown by whichever public method re-entered native code.</summary>
public sealed class PrismTree : IDisposable
{
    private readonly List<GCHandle> _ownedHandles = new();
    private readonly GCHandle _selfHandle;
    private readonly int _creatingThreadId;
    private ExceptionDispatchInfo? _parked;
    private bool _disposed;
    private ushort _lastHeight;
    private byte[] _scratch = new byte[256];

    internal nint Handle { get; private set; }

    /// <summary>The root control passed to Layout/Frame/Semantic/Run. Must be set before any of those
    /// are called (prism_c.h's headless seam and run loop both take a root explicitly).</summary>
    public Control? Root { get; set; }

    /// <summary>True while prism_tree_run has not yet returned (re-entering Run while Running is
    /// PRISM_ERR_STATE at the native layer).</summary>
    public bool Running { get; private set; }

    internal Action? OnTick { get; set; }

    public PrismTree()
    {
        _creatingThreadId = Environment.CurrentManagedThreadId;
        Handle = NativeMethods.prism_tree_new();
        if (Handle == 0)
        {
            throw new PrismException(PrismStatus.Oom, "prism_tree_new returned NULL");
        }

        // A weak handle: the tree does not need to keep ITSELF alive through this reference, and the
        // reference exists only so the Tick trampoline (fired only while Run is on the stack, i.e. the
        // tree is certainly alive via that very call) can recover the tree from `tick_user`.
        _selfHandle = GCHandle.Alloc(this, GCHandleType.Weak);
        _ownedHandles.Add(_selfHandle);
    }

    internal void CheckThread()
    {
        if (Environment.CurrentManagedThreadId != _creatingThreadId)
        {
            throw new InvalidOperationException(
                "PrismTree was accessed from a thread other than the one that created it (c-abi.md §8).");
        }
    }

    private void ThrowIfDisposed()
    {
        if (_disposed) throw new ObjectDisposedException(nameof(PrismTree));
    }

    /// <summary>Registers a GCHandle (a control's or signal's self-pin) to be freed when this tree is
    /// disposed. Every Control and every *Signal calls this once, at construction.</summary>
    internal void TrackHandle(GCHandle handle) => _ownedHandles.Add(handle);

    /// <summary>Parks the first exception raised inside a native callback; a later park while one is
    /// already pending is dropped (the first cause wins — matching "an exception escaping aborts the
    /// process", we can surface only one exception per re-entrant call anyway).</summary>
    internal void Park(Exception ex) => _parked ??= ExceptionDispatchInfo.Capture(ex);

    /// <summary>Called after every native call that can re-enter managed code. Rethrows (preserving the
    /// original stack trace) exactly once, then clears the park.</summary>
    internal void RethrowIfParked()
    {
        var parked = _parked;
        if (parked is null) return;
        _parked = null;
        parked.Throw();
    }

    internal void RaiseTick() => OnTick?.Invoke();

    public void Layout(ushort w, ushort h)
    {
        CheckThread();
        ThrowIfDisposed();
        if (Root is null) throw new InvalidOperationException("PrismTree.Root must be set before Layout.");
        PrismException.ThrowIfError(NativeMethods.prism_tree_layout(Handle, Root.Handle, w, h));
        _lastHeight = h;
    }

    public void Frame()
    {
        CheckThread();
        ThrowIfDisposed();
        PrismException.ThrowIfError(NativeMethods.prism_tree_frame(Handle));
        RethrowIfParked();
    }

    /// <summary>Two-call TOO_SMALL pattern: ask with a scratch buffer, grow exactly to the size the
    /// native side reports, ask again.</summary>
    public unsafe string RowText(ushort y)
    {
        CheckThread();
        ThrowIfDisposed();

        nuint neededLen;
        int status;
        fixed (byte* p = _scratch)
        {
            status = NativeMethods.prism_tree_row_text(Handle, y, p, (nuint)_scratch.Length, &neededLen);
        }

        if (status == (int)PrismStatus.TooSmall)
        {
            _scratch = new byte[neededLen];
            fixed (byte* p = _scratch)
            {
                status = NativeMethods.prism_tree_row_text(Handle, y, p, (nuint)_scratch.Length, &neededLen);
            }
        }

        PrismException.ThrowIfError(status);
        return Encoding.UTF8.GetString(_scratch, 0, (int)neededLen);
    }

    /// <summary>Every rendered row of the last Layout, joined by '\n'.</summary>
    public string Text()
    {
        var rows = new string[_lastHeight];
        for (ushort y = 0; y < _lastHeight; y++)
        {
            rows[y] = RowText(y);
        }
        return string.Join("\n", rows);
    }

    public unsafe void SetFocus(params Control[] controls)
    {
        CheckThread();
        ThrowIfDisposed();
        var handles = new nint[controls.Length];
        for (int i = 0; i < controls.Length; i++) handles[i] = controls[i].Handle;
        fixed (nint* p = handles)
        {
            PrismException.ThrowIfError(NativeMethods.prism_tree_set_focus(Handle, p, (nuint)handles.Length));
        }
    }

    public unsafe bool SendKey(uint key)
    {
        CheckThread();
        ThrowIfDisposed();
        byte consumed;
        PrismException.ThrowIfError(NativeMethods.prism_tree_key(Handle, key, &consumed));
        RethrowIfParked();
        return consumed != 0;
    }

    /// <summary>The cap-gated semantic projection of Root for a viewer holding <paramref
    /// name="caps"/>, via the same two-call TOO_SMALL pattern as RowText.</summary>
    public unsafe byte[] Semantic(params ushort[] caps)
    {
        CheckThread();
        ThrowIfDisposed();
        if (Root is null) throw new InvalidOperationException("PrismTree.Root must be set before Semantic.");

        var buf = new byte[256];
        nuint neededLen;
        int status;
        fixed (ushort* capsPtr = caps)
        fixed (byte* bufPtr = buf)
        {
            status = NativeMethods.prism_tree_semantic(Handle, Root.Handle, capsPtr, (nuint)caps.Length, bufPtr, (nuint)buf.Length, &neededLen);
        }

        if (status == (int)PrismStatus.TooSmall)
        {
            buf = new byte[neededLen];
            fixed (ushort* capsPtr = caps)
            fixed (byte* bufPtr = buf)
            {
                status = NativeMethods.prism_tree_semantic(Handle, Root.Handle, capsPtr, (nuint)caps.Length, bufPtr, (nuint)buf.Length, &neededLen);
            }
        }

        PrismException.ThrowIfError(status);
        if ((int)neededLen == buf.Length) return buf;
        return buf[..(int)neededLen];
    }

    /// <summary>Blocks until the program quits (terminal: quit key; native: window closed). Rethrows any
    /// exception parked by a callback (Button.Clicked, Checkbox.Changed, OnTick) fired during the run.</summary>
    public unsafe void Run(RunOptions options)
    {
        CheckThread();
        ThrowIfDisposed();
        if (Root is null) throw new InvalidOperationException("PrismTree.Root must be set before Run.");
        ArgumentNullException.ThrowIfNull(options);

        OnTick = options.OnTick;
        var titleBytes = Encoding.UTF8.GetBytes(options.Title ?? string.Empty);

        int status;
        Running = true;
        try
        {
            fixed (byte* titlePtr = titleBytes)
            {
                var opts = new PrismRunOptions
                {
                    Mode = (byte)options.Mode,
                    Width = options.Width,
                    Height = options.Height,
                    TitlePtr = titlePtr,
                    TitleLen = (nuint)titleBytes.Length,
                    OnTick = options.OnTick is null ? null : Trampolines.TickFn,
                    TickUser = GCHandle.ToIntPtr(_selfHandle),
                };
                status = NativeMethods.prism_tree_run(Handle, Root.Handle, &opts);
            }
        }
        finally
        {
            Running = false;
        }

        RethrowIfParked();
        PrismException.ThrowIfError(status);
    }

    public void Dispose()
    {
        if (_disposed) return;
        _disposed = true;

        if (Handle != 0)
        {
            NativeMethods.prism_tree_destroy(Handle);
            Handle = 0;
        }

        foreach (var handle in _ownedHandles)
        {
            if (handle.IsAllocated) handle.Free();
        }
        _ownedHandles.Clear();

        GC.SuppressFinalize(this);
    }
}
