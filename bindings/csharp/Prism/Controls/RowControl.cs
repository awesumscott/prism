using Prism.Native;

namespace Prism.Controls;

/// <summary>The three row-list controls (<see cref="List"/>, <see cref="TableView"/>, <see cref="TreeView"/>): the
/// copy chord (Ctrl+C / Ctrl+Insert copies the selection) and a per-row style hook.</summary>
public abstract class RowControl : Control, IRowControlHooks
{
    private Func<string?>? _copyText;
    private Action<RowControl, ClipboardResult>? _copied;
    private Func<uint, Style>? _rowStyle;

    private protected RowControl(PrismTree tree, nint handle) : base(tree, handle)
    {
    }

    /// <summary>What the copy chord does: the built-in selection text, or nothing (the key goes on). Setting it drops a
    /// <see cref="CopyText"/> writer.</summary>
    public CopyMode Copy
    {
        set
        {
            Tree.CheckThread();
            PrismException.ThrowIfError(NativeMethods.prism_control_set_copy(Handle, (byte)value));
            _copyText = null;
        }
    }

    /// <summary>The app's own copy text, in place of the built-in one. Called when the copy chord runs; returning null or
    /// empty copies nothing (the chord is still consumed). Set to null to restore the built-in text.</summary>
    public unsafe Func<string?>? CopyText
    {
        set
        {
            Tree.CheckThread();
            PrismException.ThrowIfError(NativeMethods.prism_control_on_copy(Handle, value is null ? null : Trampolines.CopyFn));
            _copyText = value;
        }
    }

    /// <summary>Raised after a copy that offered text, with what the clipboard answered (<see cref="ClipboardResult.Ok"/>:
    /// "copied"; <see cref="ClipboardResult.Sent"/>: "sent to the clipboard").</summary>
    public event Action<RowControl, ClipboardResult>? Copied
    {
        add
        {
            Tree.CheckThread();
            if (value is null) return;
            if (_copied is null) SetCopiedHook(true);
            _copied += value;
        }
        remove
        {
            Tree.CheckThread();
            _copied -= value;
            if (_copied is null) SetCopiedHook(false);
        }
    }

    private unsafe void SetCopiedHook(bool on) =>
        PrismException.ThrowIfError(NativeMethods.prism_control_on_copied(Handle, on ? Trampolines.CopiedFn : null));

    /// <summary>A style for row <c>row</c>, laid over the control's own: the List's row index, the TableView's data row
    /// (right under a sort) or the TreeView's visible row. Called while the control draws: keep it quick and do not touch
    /// the tree. Set to null to clear.</summary>
    public unsafe Func<uint, Style>? RowStyle
    {
        set
        {
            Tree.CheckThread();
            PrismException.ThrowIfError(NativeMethods.prism_control_on_row_style(Handle, value is null ? null : Trampolines.RowStyleFn));
            _rowStyle = value;
        }
    }

    Style IRowControlHooks.RaiseRowStyle(uint row) => _rowStyle?.Invoke(row) ?? default;
    string? IRowControlHooks.RaiseCopy() => _copyText?.Invoke();
    void IRowControlHooks.RaiseCopied(ClipboardResult result) => _copied?.Invoke(this, result);
}
