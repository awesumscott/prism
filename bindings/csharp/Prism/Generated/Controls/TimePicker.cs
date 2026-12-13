using Prism.Native;
using Prism.Signals;

namespace Prism.Controls;

// GENERATED (c-abi.md §12) from src/cabi/spec.zig's timepicker entry.
public sealed class TimePicker : Control, IUInt8PairChanged
{
    private ByteSignal? _boundHour;
    private ByteSignal? _boundMinute;
    private Action<TimePicker, byte, byte>? _changed;
    private bool _registered;

    public ByteSignal? BoundHourSignal => _boundHour;
    public ByteSignal? BoundMinuteSignal => _boundMinute;

    public TimePicker(PrismTree tree, byte hour, byte minute) : base(tree, Create(tree, hour, minute))
    {
    }

    private static nint Create(PrismTree tree, byte hour, byte minute)
    {
        tree.CheckThread();
        return PrismTree.CheckHandle(tree, NativeMethods.prism_timepicker_new(tree.Handle, hour, minute), nameof(NativeMethods.prism_timepicker_new));
    }

    public byte Hour
    {
        set
        {
            Tree.CheckThread();
            int status = NativeMethods.prism_timepicker_set_hour(Handle, value);
            Tree.RethrowIfParked();
            PrismException.ThrowIfError(status);
        }
    }

    public byte Minute
    {
        set
        {
            Tree.CheckThread();
            int status = NativeMethods.prism_timepicker_set_minute(Handle, value);
            Tree.RethrowIfParked();
            PrismException.ThrowIfError(status);
        }
    }

    public void BindHour(ByteSignal signal)
    {
        Tree.CheckThread();
        ArgumentNullException.ThrowIfNull(signal);
        // BUG-1 (01M1TAHM6C): the managed twin of the native tree-ownership check -- catch a
        // cross-tree signal here, with a clear message, rather than letting it reach the
        // native PRISM_ERR_ARG as an opaque PrismException.
        if (!ReferenceEquals(signal.Tree, Tree)) throw new ArgumentException("signal belongs to a different PrismTree", nameof(signal));
        PrismException.ThrowIfError(NativeMethods.prism_timepicker_bind_hour(Handle, signal.Handle));
        _boundHour = signal;
    }

    public void UnbindHour()
    {
        Tree.CheckThread();
        PrismException.ThrowIfError(NativeMethods.prism_timepicker_unbind_hour(Handle));
        _boundHour = null;
    }

    public void BindMinute(ByteSignal signal)
    {
        Tree.CheckThread();
        ArgumentNullException.ThrowIfNull(signal);
        // BUG-1 (01M1TAHM6C): the managed twin of the native tree-ownership check -- catch a
        // cross-tree signal here, with a clear message, rather than letting it reach the
        // native PRISM_ERR_ARG as an opaque PrismException.
        if (!ReferenceEquals(signal.Tree, Tree)) throw new ArgumentException("signal belongs to a different PrismTree", nameof(signal));
        PrismException.ThrowIfError(NativeMethods.prism_timepicker_bind_minute(Handle, signal.Handle));
        _boundMinute = signal;
    }

    public void UnbindMinute()
    {
        Tree.CheckThread();
        PrismException.ThrowIfError(NativeMethods.prism_timepicker_unbind_minute(Handle));
        _boundMinute = null;
    }

    public event Action<TimePicker, byte, byte>? Changed
    {
        add
        {
            EnsureRegistered();
            _changed += value;
        }
        remove => _changed -= value;
    }

    private unsafe void EnsureRegistered()
    {
        if (_registered) return;
        Tree.CheckThread();
        PrismException.ThrowIfError(NativeMethods.prism_timepicker_on_change(Handle, Trampolines.UInt8PairFn));
        _registered = true;
    }

    void IUInt8PairChanged.RaiseChanged(byte a, byte b) => _changed?.Invoke(this, a, b);
}
