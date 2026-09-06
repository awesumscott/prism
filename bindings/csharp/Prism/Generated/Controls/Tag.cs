using System.Text;
using Prism.Native;

namespace Prism.Controls;

// GENERATED (c-abi.md §12) from src/cabi/spec.zig's tag entry. The closable ctor variant (below) is a
// HAND export (01M1ST0E4) — Tag.initClosable's Action ctor-arg doesn't fit the generic vocabulary, so it
// is not table-mechanical, but it needs no new Kind (it constructs the SAME `tag` Kind this class wraps).
public sealed class Tag : Control
{
    public unsafe Tag(PrismTree tree, string label) : base(tree, Create(tree, label))
    {
    }

    /// <summary>The closable variant: a chip whose × close affordance invokes <paramref name="onClose"/>
    /// (cap-checked against <paramref name="cap"/>) on Enter/Space AND on <see
    /// cref="Control.Invoke"/>(Verb.Invoke, ...). Unlike Checkbox.Changed's lazy EnsureRegistered, the
    /// callback must be supplied HERE: prism_tag_new_closable bakes it into Tag's own `close_action` at
    /// construction (its keyboard path reads that field directly, bypassing the generic add-action slot
    /// table a later registration would use), so there is no deferred "subscribe" step.</summary>
    public unsafe Tag(PrismTree tree, string label, ushort cap, Action<Tag> onClose) : base(tree, CreateClosable(tree, label, cap))
    {
        ArgumentNullException.ThrowIfNull(onClose);
        // The native ctor was handed Trampolines.ActionFnFor(0) below -- claim the SAME slot (0) in the
        // managed table so Trampolines.Action0 -> DispatchAction(user, 0) -> InvokeSlot(0) reaches this
        // callback. A freshly constructed control always has slot 0 free (nothing else registers before
        // this), so RegisterActionSlot claiming anything else would mean the wiring assumption broke.
        int slot = RegisterActionSlot(c => onClose((Tag)c));
        if (slot != 0)
            throw new InvalidOperationException("prism_tag_new_closable's close callback must occupy action slot 0");
    }

    private static unsafe nint CreateClosable(PrismTree tree, string label, ushort cap)
    {
        var bytes = Encoding.UTF8.GetBytes(label);
        fixed (byte* p = bytes)
        {
            return PrismTree.CheckHandle(tree, NativeMethods.prism_tag_new_closable(tree.Handle, p, (nuint)bytes.Length, cap, Trampolines.ActionFnFor(0)), nameof(NativeMethods.prism_tag_new_closable));
        }
    }

    private static unsafe nint Create(PrismTree tree, string label)
    {
        var bytes = Encoding.UTF8.GetBytes(label);
        fixed (byte* p = bytes)
        {
            return PrismTree.CheckHandle(tree, NativeMethods.prism_tag_new(tree.Handle, p, (nuint)bytes.Length), nameof(NativeMethods.prism_tag_new));
        }
    }
}
