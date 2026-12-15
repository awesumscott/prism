using System.Runtime.InteropServices;
using System.Text;
using Prism.Native;

namespace Prism.Controls;

/// <summary>Base of every prism control wrapper. Owns the native handle, the semantic-face setters
/// common to every kind (Role/Name/Id/SetObserveCap), the generic cap-gated action surface
/// (AddAction/Invoke), and the up-to-PRISM_MAX_ACTIONS local action-slot table that backs it (see
/// Native/Trampolines.cs for why a slot, not the verb, is what a trampoline dispatches on).</summary>
public abstract class Control
{
    private readonly Action<Control>?[] _actionSlots = new Action<Control>?[NativeMethods.MaxActions];
    private protected readonly GCHandle SelfHandle;

    public PrismTree Tree { get; }
    internal nint Handle { get; }

    private protected unsafe Control(PrismTree tree, nint handle)
    {
        Tree = tree ?? throw new ArgumentNullException(nameof(tree));
        // RISK (01M1T5HZV): every Create() factory already checks the thread itself before touching the
        // native tree, but this catches any construction path that doesn't (a hand-written wrapper that
        // forgot to, or a future one) -- checked again here, once, at the base ctor everyone runs through.
        Tree.CheckThread();
        if (handle == 0) throw new PrismException(PrismStatus.Oom, "control constructor returned NULL");
        Handle = handle;

        SelfHandle = GCHandle.Alloc(this);
        Tree.TrackHandle(SelfHandle);
        PrismException.ThrowIfError(NativeMethods.prism_control_set_user(Handle, GCHandle.ToIntPtr(SelfHandle)));
    }

    public Role Role
    {
        set { Tree.CheckThread(); PrismException.ThrowIfError(NativeMethods.prism_control_set_role(Handle, (byte)value)); }
    }

    /// <summary>The control's ink (label, value text, marks). <see cref="Color.Default"/> unsets it. Applies to this control
    /// and the parts it builds, never to the content it holds.</summary>
    public Color Foreground
    {
        set { Tree.CheckThread(); PrismException.ThrowIfError(NativeMethods.prism_control_set_fg(Handle, (byte)value)); }
    }

    /// <summary>The control's surface colour. <see cref="Color.Default"/> unsets it.</summary>
    public Color Background
    {
        set { Tree.CheckThread(); PrismException.ThrowIfError(NativeMethods.prism_control_set_bg(Handle, (byte)value)); }
    }

    /// <summary>The frame affordance. <see cref="Prism.Elevation.Default"/> unsets it (the control type's own default).</summary>
    public Elevation Elevation
    {
        set { Tree.CheckThread(); PrismException.ThrowIfError(NativeMethods.prism_control_set_elevation(Handle, (byte)value)); }
    }

    /// <summary>Whether this control's label is <c>&amp;</c>-marked text: the marker is stripped, the character after it
    /// is underlined and Alt+that character activates the control (<c>&amp;&amp;</c> is a literal ampersand). On by default
    /// for the labelled kinds (Button, Checkbox, RadioButton, GroupBox, Expander, Accordion, TabControl, and the buttons of a ToolBar); a
    /// TextBlock used as a caption sets it. Set it to <c>false</c> for a label that is user data.</summary>
    public bool Mnemonics
    {
        set { Tree.CheckThread(); PrismException.ThrowIfError(NativeMethods.prism_control_set_mnemonics(Handle, (byte)(value ? 1 : 0))); }
    }

    public unsafe string Name
    {
        set
        {
            Tree.CheckThread();
            var bytes = Encoding.UTF8.GetBytes(value);
            fixed (byte* p = bytes)
            {
                PrismException.ThrowIfError(NativeMethods.prism_control_set_name(Handle, p, (nuint)bytes.Length));
            }
        }
    }

    public unsafe string Id
    {
        set
        {
            Tree.CheckThread();
            var bytes = Encoding.UTF8.GetBytes(value);
            fixed (byte* p = bytes)
            {
                PrismException.ThrowIfError(NativeMethods.prism_control_set_id(Handle, p, (nuint)bytes.Length));
            }
        }
    }

    public void SetObserveCap(ushort cap, bool tombstone)
    {
        Tree.CheckThread();
        PrismException.ThrowIfError(NativeMethods.prism_control_set_observe_cap(Handle, cap, (byte)(tombstone ? 1 : 0)));
    }

    /// <summary>PRISM_STATE_* bits (ControlState). Repaints. <c>Hovered</c> is ignored (the pointer router owns it); any other bit throws.</summary>
    public ControlState State
    {
        set { Tree.CheckThread(); PrismException.ThrowIfError(NativeMethods.prism_control_set_state(Handle, (byte)value)); }
    }

    /// <summary>The cap-set THIS control presents when the user activates it (Enter/Space/click) — a
    /// Button/Checkbox's own `invoke_caps`. Empty by default, so a cap-gated action can only fire from
    /// the keyboard/mouse if the control itself presents that cap. Copied by the native side.</summary>
    public unsafe ushort[] InvokeCaps
    {
        set
        {
            Tree.CheckThread();
            fixed (ushort* p = value)
            {
                PrismException.ThrowIfError(NativeMethods.prism_control_set_invoke_caps(Handle, p, (nuint)value.Length));
            }
        }
    }

    public unsafe Rect Rect
    {
        get
        {
            Tree.CheckThread();
            ushort x, y, w, h;
            PrismException.ThrowIfError(NativeMethods.prism_control_rect(Handle, &x, &y, &w, &h));
            return new Rect(x, y, w, h);
        }
    }

    /// <summary>Claims the next free action slot (0..PRISM_MAX_ACTIONS-1) for <paramref
    /// name="callback"/>. Used both by the generic AddAction path and by Button/Checkbox's dedicated
    /// convenience registrations, which reserve a slot the same way so a single Trampolines dispatch
    /// mechanism covers every control kind.</summary>
    private protected int RegisterActionSlot(Action<Control> callback)
    {
        for (int i = 0; i < _actionSlots.Length; i++)
        {
            if (_actionSlots[i] is null)
            {
                _actionSlots[i] = callback;
                return i;
            }
        }
        throw new PrismException(PrismStatus.Full, $"no free action slot (PRISM_MAX_ACTIONS = {NativeMethods.MaxActions})");
    }

    /// <summary>Frees a slot <see cref="RegisterActionSlot"/> claimed, when the native registration it
    /// was claimed for failed.</summary>
    private protected void ReleaseActionSlot(int slot) => _actionSlots[slot] = null;

    internal void InvokeSlot(int slot) => _actionSlots[slot]?.Invoke(this);

    /// <summary>Registers a cap-gated action: prism_control_add_action(verb, cap, trampoline). Verbs
    /// re-registered on the SAME slot replace their callback at the native layer (header comment); this
    /// wrapper always claims a fresh local slot, so re-registering the exact same Verb twice on one
    /// Control consumes two of its four slots — acceptable for slice 1's control set (no control here
    /// registers the same verb twice).</summary>
    public unsafe void AddAction(Verb verb, ushort cap, Action<Control> callback)
    {
        Tree.CheckThread();
        int slot = RegisterActionSlot(callback);
        int status = NativeMethods.prism_control_add_action(Handle, (byte)verb, cap, Trampolines.ActionFnFor(slot));
        if (status < 0)
        {
            // R7 (cabi review 01M1SQ5S3P): the native call failed (e.g. PRISM_ERR_FULL, or re-registering
            // a built-in verb) — release the managed slot `RegisterActionSlot` just claimed, or it stays
            // permanently reserved for a callback the native side never wired up, silently shrinking this
            // control's effective PRISM_MAX_ACTIONS budget by one per failed call.
            ReleaseActionSlot(slot);
            PrismException.ThrowIfError(status);
        }
    }

    /// <summary>Registers a cap-gated action with NO handler — prism_c.h's `fn` MAY be NULL: a
    /// discoverable action (the semantic wire advertises it) that simply has nothing wired up on the
    /// managed side (the app_tree.zig "Delete" shape: gated but unhandled until a later slice). Does not
    /// consume a local action slot (there is no callback to dispatch). Re-registering a control's
    /// built-in verb (e.g. Checkbox.Toggle) is PRISM_ERR_ARG regardless of whether a handler is given; the one exception is
    /// the Slider's and NumericUpDown's <c>set_value</c>, whose cap this call sets (c-abi.md).</summary>
    public unsafe void AddAction(Verb verb, ushort cap)
    {
        Tree.CheckThread();
        PrismException.ThrowIfError(NativeMethods.prism_control_add_action(Handle, (byte)verb, cap, null));
    }

    /// <summary>Drives a verb the way an agent would: prism_control_invoke, cap-checked
    /// (PRISM_ERR_DENIED / PRISM_ERR_NOT_FOUND). Rethrows any exception a callback fired during this
    /// call parked on the tree (c-abi.md §4).</summary>
    public unsafe void Invoke(Verb verb, params ushort[] caps)
    {
        Tree.CheckThread();
        int status;
        fixed (ushort* p = caps)
        {
            status = NativeMethods.prism_control_invoke(Handle, (byte)verb, p, (nuint)caps.Length);
        }
        Tree.RethrowIfParked(); // R3 (cabi review 01M1SQ5S3P): before ThrowIfError — see PrismTree.Frame
        PrismException.ThrowIfError(status);
    }

    /// <summary>The body of a row-context event's `add` (TreeView, TableView): the native hook is registered
    /// BEFORE the handler is combined, so a registration that throws leaves the event empty and the next
    /// `+=` retries it, rather than stranding a handler on a hook that was never installed.</summary>
    private protected void AddContextHandler<TControl>(ref Action<TControl, int?, ushort, ushort>? field, Action<TControl, int?, ushort, ushort>? value, Action<bool> setHook)
    {
        Tree.CheckThread();
        if (value is null) return;
        if (field is null) setHook(true);
        field += value;
    }

    /// <summary>The body of a row-context event's `remove`: drops the native hook when the last handler goes.</summary>
    private protected void RemoveContextHandler<TControl>(ref Action<TControl, int?, ushort, ushort>? field, Action<TControl, int?, ushort, ushort>? value, Action<bool> setHook)
    {
        Tree.CheckThread();
        field -= value;
        if (field is null) setHook(false);
    }
}
