using System.Runtime.InteropServices;
using Prism.Native;

namespace Prism.Controls;

/// <summary>An `Accordion` section — {title, content}. `Content` must already belong to the same tree
/// and not be parented elsewhere (parented at construction, like `TabControl.Page`).</summary>
public readonly record struct Section(string Title, Control Content);

// HAND ADAPTER (class C, 01M1SZMYSK) from src/cabi/spec.zig's FROZEN accordion entry — `[]Section` needs
// a mutable, retained arena copy (Accordion.init writes back into it), which no ArgKind expresses. See
// tools/frozen/accordion.zig.txt's header comment.
public sealed class Accordion : Control
{
    public unsafe Accordion(PrismTree tree, Section[] sections, bool singleExpand)
        : base(tree, Create(tree, sections, singleExpand))
    {
    }

    private static unsafe nint Create(PrismTree tree, Section[] sections, bool singleExpand)
    {
        tree.CheckThread();
        ArgumentNullException.ThrowIfNull(sections);
        var handles = new global::System.Collections.Generic.List<GCHandle>(); // qualified: Prism.Controls.List (this same batch) collides with the bare name
        try
        {
            var descs = new NativeMethods.PrismSectionDesc[sections.Length];
            for (int i = 0; i < sections.Length; i++)
            {
                // N6 (01M1TAHM6C): `Section` is a `record struct` -- `sections` can't hold a null
                // ELEMENT, but a default-constructed element (`new Section[3]` left un-populated) has
                // `Content == null` (a reference-typed field), which `.Handle` below would NRE on with no
                // indication of which section was the culprit.
                ArgumentNullException.ThrowIfNull(sections[i].Content, $"sections[{i}].Content");
                DescMarshal.PinUtf8(sections[i].Title, handles, out var titlePtr, out var titleLen);
                descs[i] = new NativeMethods.PrismSectionDesc
                {
                    title_ptr = titlePtr,
                    title_len = titleLen,
                    content = sections[i].Content.Handle,
                };
            }
            fixed (NativeMethods.PrismSectionDesc* descsPtr = descs)
            {
                return PrismTree.CheckHandle(
                    tree,
                    NativeMethods.prism_accordion_new(tree.Handle, descsPtr, (nuint)sections.Length, (byte)(singleExpand ? 1 : 0)),
                    nameof(NativeMethods.prism_accordion_new));
            }
        }
        finally
        {
            DescMarshal.FreeAll(handles);
        }
    }

    /// <summary>Expand<->collapse section `index` (`single_expand` collapses the others).</summary>
    public void Toggle(uint index)
    {
        Tree.CheckThread();
        PrismException.ThrowIfError(NativeMethods.prism_accordion_toggle(Handle, index));
    }

    public unsafe bool IsExpanded(uint index)
    {
        Tree.CheckThread();
        byte v;
        PrismException.ThrowIfError(NativeMethods.prism_accordion_expanded(Handle, index, &v));
        return v != 0;
    }
}
