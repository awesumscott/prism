using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using System.Text;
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
    /// <summary>The managed object a callback's `user` GCHandle points at, or null if it is not a <typeparamref name="T"/>.</summary>
    private static T? Target<T>(nint user) where T : class => GCHandle.FromIntPtr(user).Target as T;

    /// <summary>UTF-8 `(ptr, len)` from native to a managed string; an empty span is the empty string.</summary>
    internal static string Utf8(byte* ptr, nuint len) => len == 0 ? string.Empty : Encoding.UTF8.GetString(ptr, checked((int)len));

    /// <summary>Parks `ex` on the control's tree. R2 (cabi review 01M1SQ5S3P): `Park` itself allocates
    /// (ExceptionDispatchInfo.Capture) and so can itself throw (OOM) — c-abi.md §4 is unconditional, so
    /// THAT throw must never escape a trampoline either; swallow it rather than abort the process.</summary>
    private static void Guard(Control? ctrl, Exception ex) => Guard(ctrl?.Tree, ex);

    private static void Guard(PrismTree? tree, Exception ex)
    {
        try
        {
            tree?.Park(ex);
        }
        catch
        {
            // Nothing more to do — see above.
        }
    }

    /// <summary>Writes `value` as UTF-8 into the native `out`/`outCap` scratch buffer and reports the
    /// byte count through `outLen`. 01M28K4R6: a raw byte-count truncation can land mid-code-point —
    /// every string crossing this ABI is UTF-8 by contract (c-abi.md §3) — so back the count off over
    /// UTF-8 continuation bytes (0b10xxxxxx) to the code-point boundary at or below `outCap`.</summary>
    internal static void WriteUtf8Truncated(string value, byte* out_, nuint outCap, nuint* outLen)
    {
        var bytes = Encoding.UTF8.GetBytes(value);
        var n = (int)Math.Min((nuint)bytes.Length, outCap);
        if (n < bytes.Length)
        {
            while (n > 0 && (bytes[n] & 0xC0) == 0x80) n--;
        }
        for (var i = 0; i < n; i++) out_[i] = bytes[i];
        *outLen = (nuint)n;
    }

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
            ctrl = Target<Control>(user);
            ctrl?.InvokeSlot(slot);
        }
        catch (Exception ex)
        {
            Guard(ctrl, ex);
        }
    }

    [UnmanagedCallersOnly(CallConvs = new[] { typeof(CallConvCdecl) })]
    public static void BoolChanged(nint control, byte value, nint user)
    {
        Checkbox? cb = null;
        try
        {
            cb = Target<Checkbox>(user);
            cb?.RaiseChanged(value != 0);
        }
        catch (Exception ex)
        {
            Guard(cb, ex);
        }
    }

    [UnmanagedCallersOnly(CallConvs = new[] { typeof(CallConvCdecl) })]
    public static void Tick(nint user)
    {
        PrismTree? tree = null;
        try
        {
            tree = Target<PrismTree>(user);
            tree?.RaiseTick();
        }
        catch (Exception ex)
        {
            Guard(tree, ex);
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

    [UnmanagedCallersOnly(CallConvs = new[] { typeof(CallConvCdecl) })]
    public static void Float32Changed(nint control, float value, nint user)
    {
        object? target = null;
        try
        {
            target = Target<object>(user);
            (target as IFloatChanged)?.RaiseChanged(value);
        }
        catch (Exception ex)
        {
            Guard(target as Control, ex);
        }
    }

    public static delegate* unmanaged[Cdecl]<nint, float, nint, void> Float32Fn => &Float32Changed;

    [UnmanagedCallersOnly(CallConvs = new[] { typeof(CallConvCdecl) })]
    public static void UInt32Changed(nint control, uint value, nint user)
    {
        object? target = null;
        try
        {
            target = Target<object>(user);
            (target as IUInt32Changed)?.RaiseChanged(value);
        }
        catch (Exception ex)
        {
            Guard(target as Control, ex);
        }
    }

    public static delegate* unmanaged[Cdecl]<nint, uint, nint, void> UInt32Fn => &UInt32Changed;

    [UnmanagedCallersOnly(CallConvs = new[] { typeof(CallConvCdecl) })]
    public static void UInt8PairChanged(nint control, byte a, byte b, nint user)
    {
        object? target = null;
        try
        {
            target = Target<object>(user);
            (target as IUInt8PairChanged)?.RaiseChanged(a, b);
        }
        catch (Exception ex)
        {
            Guard(target as Control, ex);
        }
    }

    public static delegate* unmanaged[Cdecl]<nint, byte, byte, nint, void> UInt8PairFn => &UInt8PairChanged;

    [UnmanagedCallersOnly(CallConvs = new[] { typeof(CallConvCdecl) })]
    public static void ColorChanged(nint control, byte value, nint user)
    {
        object? target = null;
        try
        {
            target = Target<object>(user);
            (target as IColorChanged)?.RaiseChanged((Color)value);
        }
        catch (Exception ex)
        {
            Guard(target as Control, ex);
        }
    }

    public static delegate* unmanaged[Cdecl]<nint, byte, nint, void> ColorFn => &ColorChanged;

    public static delegate* unmanaged[Cdecl]<nint, void> TickFn => &Tick;

    // ── class B str-valued hooks (01M1ST0DP, ABI minor 3: prism_str_fn) ───────────────────────────────
    [UnmanagedCallersOnly(CallConvs = new[] { typeof(CallConvCdecl) })]
    public static void StrChanged(nint control, byte* ptr, nuint len, nint user)
    {
        object? target = null;
        try
        {
            target = Target<object>(user);
            var value = Utf8(ptr, len);
            (target as IStrChanged)?.RaiseStrChanged(value);
        }
        catch (Exception ex)
        {
            Guard(target as Control, ex);
        }
    }

    public static delegate* unmanaged[Cdecl]<nint, byte*, nuint, nint, void> StrChangedFn => &StrChanged;

    [UnmanagedCallersOnly(CallConvs = new[] { typeof(CallConvCdecl) })]
    public static void StrSubmit(nint control, byte* ptr, nuint len, nint user)
    {
        object? target = null;
        try
        {
            target = Target<object>(user);
            var value = Utf8(ptr, len);
            (target as IStrSubmit)?.RaiseStrSubmit(value);
        }
        catch (Exception ex)
        {
            Guard(target as Control, ex);
        }
    }

    public static delegate* unmanaged[Cdecl]<nint, byte*, nuint, nint, void> StrSubmitFn => &StrSubmit;

    // ── per-item hooks (01M1SZMYSK, ABI minor 5: prism_index_fn/prism_index_str_fn/prism_eval_fn) ──────

    [UnmanagedCallersOnly(CallConvs = new[] { typeof(CallConvCdecl) })]
    public static void IndexInvoked(nint control, uint index, nint user)
    {
        object? target = null;
        try
        {
            target = Target<object>(user);
            (target as IIndexInvoked)?.RaiseIndexInvoked(index);
        }
        catch (Exception ex)
        {
            Guard(target as Control, ex);
        }
    }

    public static delegate* unmanaged[Cdecl]<nint, uint, nint, void> IndexFn => &IndexInvoked;

    /// <summary>`prism_cell_fn` (ABI major 4, 01M28J533) — the per-CELL twin of <see cref="IndexInvoked"/>
    /// for a control whose interactive unit is a (row, column) pair: TableView's control-column cell
    /// buttons. `control` is the TableView's handle; the cell's own embedded Button has none.</summary>
    [UnmanagedCallersOnly(CallConvs = new[] { typeof(CallConvCdecl) })]
    public static void CellInvoked(nint control, uint row, uint col, nint user)
    {
        object? target = null;
        try
        {
            target = Target<object>(user);
            (target as ICellInvoked)?.RaiseCellInvoked(row, col);
        }
        catch (Exception ex)
        {
            Guard(target as Control, ex);
        }
    }

    public static delegate* unmanaged[Cdecl]<nint, uint, uint, nint, void> CellFn => &CellInvoked;

    /// <summary>`prism_row_context_fn` (ABI minor 7, 01M8XMBKFP) — TableView's context request. `row` is the data
    /// row or `PRISM_ROW_NONE` (0xFFFFFFFF), which reaches the handler as null.</summary>
    [UnmanagedCallersOnly(CallConvs = new[] { typeof(CallConvCdecl) })]
    public static void RowContext(nint control, uint row, ushort x, ushort y, nint user)
    {
        object? target = null;
        try
        {
            target = Target<object>(user);
            (target as IRowContext)?.RaiseContext(row == uint.MaxValue ? null : (int)row, x, y);
        }
        catch (Exception ex)
        {
            Guard(target as Control, ex);
        }
    }

    public static delegate* unmanaged[Cdecl]<nint, uint, ushort, ushort, nint, void> RowContextFn => &RowContext;

    /// <summary>`prism_style` (A1): a style as three bytes, 0 = unset in each.</summary>
    [StructLayout(LayoutKind.Sequential)]
    public struct PrismStyle
    {
        public byte Fg;
        public byte Bg;
        public byte Elevation;
        public byte Pad;
    }

    /// <summary>`prism_row_style_fn` (A1): fills <c>*style</c> for the row, from the control's RowStyle callback.</summary>
    [UnmanagedCallersOnly(CallConvs = new[] { typeof(CallConvCdecl) })]
    public static void RowStyle(nint control, uint row, PrismStyle* style, nint user)
    {
        object? target = null;
        PrismTree? drawing = null;
        try
        {
            target = Target<object>(user);
            if (target is IRowControlHooks h)
            {
                drawing = (target as Control)?.Tree;
                drawing?.EnterDraw(); // the tree is mid-paint: a Layout / Frame / Dispose from here throws State
                var s = h.RaiseRowStyle(row);
                style->Fg = (byte)s.Foreground;
                style->Bg = (byte)s.Background;
                style->Elevation = (byte)s.Elevation;
            }
        }
        catch (Exception ex)
        {
            Guard(target as Control, ex);
        }
        finally
        {
            drawing?.ExitDraw();
        }
    }

    public static delegate* unmanaged[Cdecl]<nint, uint, PrismStyle*, nint, void> RowStyleFn => &RowStyle;

    /// <summary>`prism_copy_fn` (A1): writes the app's copy text through prism_copy_put.</summary>
    [UnmanagedCallersOnly(CallConvs = new[] { typeof(CallConvCdecl) })]
    public static void Copy(nint control, nint @out, nint user)
    {
        object? target = null;
        try
        {
            target = Target<object>(user);
            var text = (target as IRowControlHooks)?.RaiseCopy();
            if (!string.IsNullOrEmpty(text))
            {
                var bytes = Encoding.UTF8.GetBytes(text);
                fixed (byte* p = bytes)
                {
                    NativeMethods.prism_copy_put(@out, p, (nuint)bytes.Length);
                }
            }
        }
        catch (Exception ex)
        {
            Guard(target as Control, ex);
        }
    }

    public static delegate* unmanaged[Cdecl]<nint, nint, nint, void> CopyFn => &Copy;

    /// <summary>`prism_copied_fn` (A1): the clipboard's answer, 0 ok, 1 sent, 2 unsupported, 3 failed.</summary>
    [UnmanagedCallersOnly(CallConvs = new[] { typeof(CallConvCdecl) })]
    public static void Copied(nint control, byte result, nint user)
    {
        object? target = null;
        try
        {
            target = Target<object>(user);
            (target as IRowControlHooks)?.RaiseCopied(result switch
            {
                0 => ClipboardResult.Ok,
                1 => ClipboardResult.Sent,
                2 => ClipboardResult.Unsupported,
                _ => ClipboardResult.Failed,
            });
        }
        catch (Exception ex)
        {
            Guard(target as Control, ex);
        }
    }

    public static delegate* unmanaged[Cdecl]<nint, byte, nint, void> CopiedFn => &Copied;

    [UnmanagedCallersOnly(CallConvs = new[] { typeof(CallConvCdecl) })]
    public static void IndexStrChanged(nint control, uint index, byte* ptr, nuint len, nint user)
    {
        object? target = null;
        try
        {
            target = Target<object>(user);
            var value = Utf8(ptr, len);
            (target as IIndexStrChanged)?.RaiseIndexStrChanged(index, value);
        }
        catch (Exception ex)
        {
            Guard(target as Control, ex);
        }
    }

    public static delegate* unmanaged[Cdecl]<nint, uint, byte*, nuint, nint, void> IndexStrFn => &IndexStrChanged;

    /// <summary>The shared body of <see cref="Eval"/> and <see cref="Complete"/> (identical wire shape,
    /// `prism_eval_fn`): decodes the input, asks `raise` for the managed result, and writes it into the
    /// native-owned out buffer. Returns 1 if it produced output, 0 for none or a parked exception.</summary>
    private static byte TextHook(nint user, byte* inPtr, nuint inLen, byte* out_, nuint outCap, nuint* outLen, Func<object?, string, string?> raise)
    {
        object? target = null;
        try
        {
            target = Target<object>(user);
            var result = raise(target, Utf8(inPtr, inLen));
            if (result is null) return 0;
            WriteUtf8Truncated(result, out_, outCap, outLen);
            return 1;
        }
        catch (Exception ex)
        {
            Guard(target as Control, ex);
            return 0;
        }
    }

    /// <summary>Repl's `on_eval` (prism_eval_fn) — the ONE callback in this ABI that RETURNS data. Writes
    /// the managed handler's result (if any) into the native-owned `out`/`outCap` scratch buffer (the
    /// SAME out-buffer convention `PrismEvalFn`'s Zig doc describes) and reports whether it produced
    /// output.</summary>
    [UnmanagedCallersOnly(CallConvs = new[] { typeof(CallConvCdecl) })]
    public static byte Eval(nint control, byte* inPtr, nuint inLen, byte* out_, nuint outCap, nuint* outLen, nint user)
        => TextHook(user, inPtr, inLen, out_, outCap, outLen, static (t, s) => (t as IEval)?.RaiseEval(s));

    public static delegate* unmanaged[Cdecl]<nint, byte*, nuint, byte*, nuint, nuint*, nint, byte> EvalFn => &Eval;

    // ── ABI major 2 (01M28J4W2): Repl's popup-completion seam ──────────────────────────────────────────

    /// <summary>Repl's `on_candidates` (prism_strlist_fn) — pushes each managed candidate string into the
    /// native-owned PrismStrSink via prism_strsink_push, matching the callback's "1 keep / 0 discard"
    /// contract (c-abi.md §4a). A failed push (a negative status) throws PrismException, which the catch
    /// parks (the calling API rethrows it) and returns 0, discarding the whole list.</summary>
    [UnmanagedCallersOnly(CallConvs = new[] { typeof(CallConvCdecl) })]
    public static byte Candidates(nint control, byte* inPtr, nuint inLen, nint sink, nint user)
    {
        object? target = null;
        try
        {
            target = Target<object>(user);
            var prefix = Utf8(inPtr, inLen);
            var result = (target as ICandidates)?.RaiseCandidates(prefix);
            if (result is null) return 0;
            foreach (var s in result)
            {
                var bytes = Encoding.UTF8.GetBytes(s ?? string.Empty);
                fixed (byte* p = bytes)
                {
                    int status = NativeMethods.prism_strsink_push(sink, bytes.Length == 0 ? null : p, (nuint)bytes.Length);
                    // A failed push discards the whole list AND surfaces (§4a): thrown here, the catch below
                    // parks it and returns 0, so the API that re-entered rethrows it.
                    if (status < 0) throw new PrismException(status);
                }
            }
            return 1;
        }
        catch (Exception ex)
        {
            Guard(target as Control, ex);
            return 0;
        }
    }

    public static delegate* unmanaged[Cdecl]<nint, byte*, nuint, nint, nint, byte> CandidatesFn => &Candidates;

    /// <summary>Repl's `on_complete` (prism_eval_fn's shape, reused — c-abi.md §9b) — the suffix-completion
    /// seam. A SEPARATE trampoline from <see cref="Eval"/> despite the identical wire shape: dispatching
    /// through <see cref="IComplete"/> (not <see cref="IEval"/>) keeps the submit-eval and Tab-complete
    /// hooks from conflating on a control that wires both.</summary>
    [UnmanagedCallersOnly(CallConvs = new[] { typeof(CallConvCdecl) })]
    public static byte Complete(nint control, byte* inPtr, nuint inLen, byte* out_, nuint outCap, nuint* outLen, nint user)
        => TextHook(user, inPtr, inLen, out_, outCap, outLen, static (t, s) => (t as IComplete)?.RaiseComplete(s));

    public static delegate* unmanaged[Cdecl]<nint, byte*, nuint, byte*, nuint, nuint*, nint, byte> CompleteFn => &Complete;
}

/// <summary>Implemented by a wrapper control whose native `on_change` carries an f32 value (Slider,
/// ScrollBar, …) — `Trampolines.Float32Changed` dispatches to this instead of a per-control static
/// callback (the same one trampoline serves every f32-valued control).</summary>
internal interface IFloatChanged
{
    void RaiseChanged(float value);
}

/// <summary>Implemented by a wrapper control whose native `on_change` carries a usize-as-uint32 value
/// (Stepper, …) — see <see cref="IFloatChanged"/>'s doc.</summary>
internal interface IUInt32Changed
{
    void RaiseChanged(uint value);
}

/// <summary>Implemented by a wrapper control whose native `on_change` carries two `uint8_t` values
/// (TimePicker's hour+minute) — `Trampolines.UInt8PairChanged` dispatches to this.</summary>
internal interface IUInt8PairChanged
{
    void RaiseChanged(byte a, byte b);
}

/// <summary>Implemented by a wrapper control whose native `on_change` carries an enum-valued `uint8_t`
/// tag (ColorPicker's `Color`) — `Trampolines.ColorChanged` dispatches to this after casting the tag
/// back to <see cref="Prism.Color"/>.</summary>
internal interface IColorChanged
{
    void RaiseChanged(Color value);
}

/// <summary>Implemented by a wrapper control whose native on_change carries a str value (TextInput) —
/// `Trampolines.StrChanged` dispatches to this after decoding the (ptr, len) to a managed string
/// (01M1ST0DP, ABI minor 3).</summary>
internal interface IStrChanged
{
    void RaiseStrChanged(string value);
}

/// <summary>Implemented by a wrapper control whose native on_submit carries a str value (TextInput,
/// Console) — a SEPARATE interface from <see cref="IStrChanged"/> (not the same method name) because
/// TextInput needs BOTH hooks active on the SAME managed object simultaneously.</summary>
internal interface IStrSubmit
{
    void RaiseStrSubmit(string value);
}

/// <summary>Implemented by a wrapper control whose interactive unit is a single ITEM, not the whole
/// control (Breadcrumb segments, ContextMenu entries) — `Trampolines.IndexInvoked` dispatches to this
/// with the fired item's index (01M1SZMYSK, ABI minor 5).</summary>
internal interface IIndexInvoked
{
    void RaiseIndexInvoked(uint index);
}

/// <summary>Implemented by a wrapper control whose interactive unit is a CELL — a (row, column) pair
/// rather than one index (TableView's control-column buttons) — `Trampolines.CellInvoked` dispatches to
/// this with the fired cell's data row and column (01M28J533, ABI major 4).</summary>
internal interface ICellInvoked
{
    void RaiseCellInvoked(uint row, uint col);
}

/// <summary>Implemented by a wrapper control that answers a context request (TableView) —
/// `Trampolines.RowContext` dispatches to this with the data row (null for none) and the request point.</summary>
internal interface IRowContext
{
    void RaiseContext(int? row, ushort x, ushort y);
}

/// <summary>Implemented by <see cref="RowControl"/> (List, TableView, TreeView): the row-style, copy-writer and copied hooks
/// the trampolines dispatch to.</summary>
internal interface IRowControlHooks
{
    Style RaiseRowStyle(uint row);
    string? RaiseCopy();
    void RaiseCopied(ClipboardResult result);
}

/// <summary>Implemented by a wrapper control whose per-item hook ALSO carries a str payload keyed by
/// index (PropertyGrid's `on_commit(row, new_value)`) — `Trampolines.IndexStrChanged` dispatches to this.</summary>
internal interface IIndexStrChanged
{
    void RaiseIndexStrChanged(uint index, string value);
}

/// <summary>Implemented by Repl — the one control whose native hook RETURNS data
/// (`Trampolines.Eval`/`prism_eval_fn`). Returning `null` reports "no output".</summary>
internal interface IEval
{
    string? RaiseEval(string command);
}

/// <summary>Implemented by Repl — the popup-completion seam's candidates hook
/// (`Trampolines.Candidates`/`prism_strlist_fn`, ABI major 2). Returning `null` reports "no result";
/// an empty sequence is a valid (if useless) commit.</summary>
internal interface ICandidates
{
    IEnumerable<string>? RaiseCandidates(string prefix);
}

/// <summary>Implemented by Repl — the suffix-completion seam (`Trampolines.Complete`, ABI major 2,
/// reusing `prism_eval_fn`'s shape). A SEPARATE interface from <see cref="IEval"/> so the two hooks never
/// conflate on a control wiring both.</summary>
internal interface IComplete
{
    string? RaiseComplete(string prefix);
}
