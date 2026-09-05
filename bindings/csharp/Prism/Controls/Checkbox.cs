using System.Text;
using Prism.Native;

namespace Prism.Controls;

/// <summary>A Checkbox is BORN with a built-in Toggle action (c-abi.md §6/header: "a Checkbox is born
/// with .toggle"). Calling AddAction(Verb.Toggle, ...) — with or without a handler — on a Checkbox is
/// therefore PRISM_ERR_ARG (re-registering a built-in verb); use Changed to observe state changes and
/// Checked to read/write the value instead.</summary>
public sealed class Checkbox : Control
{
    private Action<Checkbox, bool>? _changed;
    private bool _registered;

    public unsafe Checkbox(PrismTree tree, string text, bool @checked) : base(tree, Create(tree, text, @checked))
    {
    }

    private static unsafe nint Create(PrismTree tree, string text, bool @checked)
    {
        var bytes = Encoding.UTF8.GetBytes(text);
        fixed (byte* p = bytes)
        {
            return PrismTree.CheckHandle(tree, NativeMethods.prism_checkbox_new(tree.Handle, p, (nuint)bytes.Length, (byte)(@checked ? 1 : 0)), nameof(NativeMethods.prism_checkbox_new));
        }
    }

    /// <summary>Setting Checked can fire on_change synchronously inside the native call, so this
    /// re-entrant path also rethrows any parked exception, same as Frame/SendKey/Run/Invoke. Fires
    /// on_change only if the value actually changed (a same-value write is a silent no-op).</summary>
    public unsafe bool Checked
    {
        get
        {
            Tree.CheckThread();
            byte v;
            PrismException.ThrowIfError(NativeMethods.prism_checkbox_get_checked(Handle, &v));
            return v != 0;
        }
        set
        {
            Tree.CheckThread();
            PrismException.ThrowIfError(NativeMethods.prism_checkbox_set_checked(Handle, (byte)(value ? 1 : 0)));
            Tree.RethrowIfParked();
        }
    }

    public event Action<Checkbox, bool>? Changed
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
        PrismException.ThrowIfError(NativeMethods.prism_checkbox_on_change(Handle, Trampolines.BoolFn));
        _registered = true;
    }

    internal void RaiseChanged(bool value) => _changed?.Invoke(this, value);
}
