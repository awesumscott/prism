using System.Text;
using Prism.Native;

namespace Prism.Controls;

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
            return NativeMethods.prism_checkbox_new(tree.Handle, p, (nuint)bytes.Length, (byte)(@checked ? 1 : 0));
        }
    }

    /// <summary>Setting Checked can fire on_change synchronously inside the native call, so this
    /// re-entrant path also rethrows any parked exception, same as Frame/SendKey/Run/Invoke.</summary>
    public unsafe bool Checked
    {
        get
        {
            Tree.CheckThread();
            byte v;
            PrismException.ThrowIfError(NativeMethods.prism_checkbox_get(Handle, &v));
            return v != 0;
        }
        set
        {
            Tree.CheckThread();
            PrismException.ThrowIfError(NativeMethods.prism_checkbox_set(Handle, (byte)(value ? 1 : 0)));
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
