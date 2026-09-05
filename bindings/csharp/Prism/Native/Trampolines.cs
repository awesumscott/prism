using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using Prism.Controls;

namespace Prism.Native;

/// <summary>The UnmanagedCallersOnly entry points prism_c calls back into. c-abi.md §4: "An exception
/// escaping an unmanaged callback aborts the process" — so every method here wraps its ENTIRE body in a
/// catch-all and parks the exception on the owning tree instead of letting it unwind into native frames.
/// The managed call that re-entered native code (Control.Invoke, PrismTree.Frame/SendKey/Run, a
/// Checkbox.Checked set) rethrows the parked exception after the native call returns.
///
/// There are exactly PRISM_MAX_ACTIONS (4) action trampolines because prism_control_add_action's
/// callback shape carries no verb/slot identity — (control, user) only. Each Control owns up to 4
/// action slots (Control.RegisterActionSlot); slot N is always wired to the ActionN trampoline, and the
/// trampoline dispatches purely on which control (via GCHandle) and which slot fired, needing no verb
/// lookup because the slot's callback IS the verb-specific behavior chosen at registration time.</summary>
internal static unsafe class Trampolines
{
    [UnmanagedCallersOnly(CallConvs = new[] { typeof(CallConvCdecl) })]
    public static void Action0(nint control, nint user) => DispatchAction(user, 0);

    [UnmanagedCallersOnly(CallConvs = new[] { typeof(CallConvCdecl) })]
    public static void Action1(nint control, nint user) => DispatchAction(user, 1);

    [UnmanagedCallersOnly(CallConvs = new[] { typeof(CallConvCdecl) })]
    public static void Action2(nint control, nint user) => DispatchAction(user, 2);

    [UnmanagedCallersOnly(CallConvs = new[] { typeof(CallConvCdecl) })]
    public static void Action3(nint control, nint user) => DispatchAction(user, 3);

    private static void DispatchAction(nint user, int slot)
    {
        Control? ctrl = null;
        try
        {
            ctrl = GCHandle.FromIntPtr(user).Target as Control;
            ctrl?.InvokeSlot(slot);
        }
        catch (Exception ex)
        {
            ctrl?.Tree.Park(ex);
        }
    }

    [UnmanagedCallersOnly(CallConvs = new[] { typeof(CallConvCdecl) })]
    public static void BoolChanged(nint control, byte value, nint user)
    {
        Checkbox? cb = null;
        try
        {
            cb = GCHandle.FromIntPtr(user).Target as Checkbox;
            cb?.RaiseChanged(value != 0);
        }
        catch (Exception ex)
        {
            cb?.Tree.Park(ex);
        }
    }

    [UnmanagedCallersOnly(CallConvs = new[] { typeof(CallConvCdecl) })]
    public static void Tick(nint user)
    {
        PrismTree? tree = null;
        try
        {
            tree = GCHandle.FromIntPtr(user).Target as PrismTree;
            tree?.RaiseTick();
        }
        catch (Exception ex)
        {
            tree?.Park(ex);
        }
    }

    public static delegate* unmanaged[Cdecl]<nint, nint, void> ActionFnFor(int slot) => slot switch
    {
        0 => &Action0,
        1 => &Action1,
        2 => &Action2,
        3 => &Action3,
        _ => throw new ArgumentOutOfRangeException(nameof(slot), slot, $"slot must be in [0, {NativeMethods.MaxActions})"),
    };

    public static delegate* unmanaged[Cdecl]<nint, byte, nint, void> BoolFn => &BoolChanged;

    public static delegate* unmanaged[Cdecl]<nint, void> TickFn => &Tick;
}
