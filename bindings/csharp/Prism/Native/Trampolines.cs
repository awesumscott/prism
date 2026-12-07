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
            // R2 (cabi review 01M1SQ5S3P): `Park` itself allocates (ExceptionDispatchInfo.Capture) and
            // so can itself throw (OOM) — c-abi.md §4 is unconditional ("an exception escaping an
            // unmanaged callback aborts the process"), so THAT throw must never escape this trampoline
            // either. Best-effort: swallow it rather than let a park failure abort the process for what
            // was already an exceptional path.
            try
            {
                ctrl?.Tree.Park(ex);
            }
            catch
            {
                // Nothing more to do — see comment above.
            }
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
            try
            {
                cb?.Tree.Park(ex); // R2: Park can itself throw — see DispatchAction's comment
            }
            catch
            {
            }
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
            try
            {
                tree?.Park(ex); // R2: Park can itself throw — see DispatchAction's comment
            }
            catch
            {
            }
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
        Control? ctrl = null;
        try
        {
            var target = GCHandle.FromIntPtr(user).Target;
            ctrl = target as Control;
            (target as IFloatChanged)?.RaiseChanged(value);
        }
        catch (Exception ex)
        {
            try
            {
                ctrl?.Tree.Park(ex); // R2: Park can itself throw — see DispatchAction's comment
            }
            catch
            {
            }
        }
    }

    public static delegate* unmanaged[Cdecl]<nint, float, nint, void> Float32Fn => &Float32Changed;

    [UnmanagedCallersOnly(CallConvs = new[] { typeof(CallConvCdecl) })]
    public static void UInt32Changed(nint control, uint value, nint user)
    {
        Control? ctrl = null;
        try
        {
            var target = GCHandle.FromIntPtr(user).Target;
            ctrl = target as Control;
            (target as IUInt32Changed)?.RaiseChanged(value);
        }
        catch (Exception ex)
        {
            try
            {
                ctrl?.Tree.Park(ex);
            }
            catch
            {
            }
        }
    }

    public static delegate* unmanaged[Cdecl]<nint, uint, nint, void> UInt32Fn => &UInt32Changed;

    [UnmanagedCallersOnly(CallConvs = new[] { typeof(CallConvCdecl) })]
    public static void UInt8PairChanged(nint control, byte a, byte b, nint user)
    {
        Control? ctrl = null;
        try
        {
            var target = GCHandle.FromIntPtr(user).Target;
            ctrl = target as Control;
            (target as IUInt8PairChanged)?.RaiseChanged(a, b);
        }
        catch (Exception ex)
        {
            try
            {
                ctrl?.Tree.Park(ex); // R2: Park can itself throw — see DispatchAction's comment
            }
            catch
            {
            }
        }
    }

    public static delegate* unmanaged[Cdecl]<nint, byte, byte, nint, void> UInt8PairFn => &UInt8PairChanged;

    [UnmanagedCallersOnly(CallConvs = new[] { typeof(CallConvCdecl) })]
    public static void ColorChanged(nint control, byte value, nint user)
    {
        Control? ctrl = null;
        try
        {
            var target = GCHandle.FromIntPtr(user).Target;
            ctrl = target as Control;
            (target as IColorChanged)?.RaiseChanged((Color)value);
        }
        catch (Exception ex)
        {
            try
            {
                ctrl?.Tree.Park(ex); // R2: Park can itself throw — see DispatchAction's comment
            }
            catch
            {
            }
        }
    }

    public static delegate* unmanaged[Cdecl]<nint, byte, nint, void> ColorFn => &ColorChanged;

    public static delegate* unmanaged[Cdecl]<nint, void> TickFn => &Tick;

    // ── class B str-valued hooks (01M1ST0DP, ABI minor 3: prism_str_fn) ───────────────────────────────
    [UnmanagedCallersOnly(CallConvs = new[] { typeof(CallConvCdecl) })]
    public static void StrChanged(nint control, byte* ptr, nuint len, nint user)
    {
        Control? ctrl = null;
        try
        {
            var target = GCHandle.FromIntPtr(user).Target;
            ctrl = target as Control;
            var value = len == 0 ? string.Empty : Encoding.UTF8.GetString(ptr, checked((int)len));
            (target as IStrChanged)?.RaiseStrChanged(value);
        }
        catch (Exception ex)
        {
            try
            {
                ctrl?.Tree.Park(ex); // R2: Park can itself throw — see DispatchAction's comment
            }
            catch
            {
            }
        }
    }

    public static delegate* unmanaged[Cdecl]<nint, byte*, nuint, nint, void> StrChangedFn => &StrChanged;

    [UnmanagedCallersOnly(CallConvs = new[] { typeof(CallConvCdecl) })]
    public static void StrSubmit(nint control, byte* ptr, nuint len, nint user)
    {
        Control? ctrl = null;
        try
        {
            var target = GCHandle.FromIntPtr(user).Target;
            ctrl = target as Control;
            var value = len == 0 ? string.Empty : Encoding.UTF8.GetString(ptr, checked((int)len));
            (target as IStrSubmit)?.RaiseStrSubmit(value);
        }
        catch (Exception ex)
        {
            try
            {
                ctrl?.Tree.Park(ex);
            }
            catch
            {
            }
        }
    }

    public static delegate* unmanaged[Cdecl]<nint, byte*, nuint, nint, void> StrSubmitFn => &StrSubmit;

    // ── per-item hooks (01M1SZMYSK, ABI minor 5: prism_index_fn/prism_index_str_fn/prism_eval_fn) ──────

    [UnmanagedCallersOnly(CallConvs = new[] { typeof(CallConvCdecl) })]
    public static void IndexInvoked(nint control, uint index, nint user)
    {
        Control? ctrl = null;
        try
        {
            var target = GCHandle.FromIntPtr(user).Target;
            ctrl = target as Control;
            (target as IIndexInvoked)?.RaiseIndexInvoked(index);
        }
        catch (Exception ex)
        {
            try
            {
                ctrl?.Tree.Park(ex);
            }
            catch
            {
            }
        }
    }

    public static delegate* unmanaged[Cdecl]<nint, uint, nint, void> IndexFn => &IndexInvoked;

    /// <summary>`prism_cell_fn` (ABI major 4, 01M28J533) — the per-CELL twin of <see cref="IndexInvoked"/>
    /// for a control whose interactive unit is a (row, column) pair: TableView's control-column cell
    /// buttons. `control` is the TableView's handle; the cell's own embedded Button has none.</summary>
    [UnmanagedCallersOnly(CallConvs = new[] { typeof(CallConvCdecl) })]
    public static void CellInvoked(nint control, uint row, uint col, nint user)
    {
        Control? ctrl = null;
        try
        {
            var target = GCHandle.FromIntPtr(user).Target;
            ctrl = target as Control;
            (target as ICellInvoked)?.RaiseCellInvoked(row, col);
        }
        catch (Exception ex)
        {
            try
            {
                ctrl?.Tree.Park(ex);
            }
            catch
            {
            }
        }
    }

    public static delegate* unmanaged[Cdecl]<nint, uint, uint, nint, void> CellFn => &CellInvoked;

    /// <summary>`prism_row_context_fn` (ABI minor 7, 01M8XMBKFP) — TableView's context request. `row` is the data
    /// row or `PRISM_ROW_NONE` (0xFFFFFFFF), which reaches the handler as null.</summary>
    [UnmanagedCallersOnly(CallConvs = new[] { typeof(CallConvCdecl) })]
    public static void RowContext(nint control, uint row, ushort x, ushort y, nint user)
    {
        Control? ctrl = null;
        try
        {
            var target = GCHandle.FromIntPtr(user).Target;
            ctrl = target as Control;
            (target as IRowContext)?.RaiseContext(row == uint.MaxValue ? null : (int)row, x, y);
        }
        catch (Exception ex)
        {
            try
            {
                ctrl?.Tree.Park(ex);
            }
            catch
            {
            }
        }
    }

    public static delegate* unmanaged[Cdecl]<nint, uint, ushort, ushort, nint, void> RowContextFn => &RowContext;

    [UnmanagedCallersOnly(CallConvs = new[] { typeof(CallConvCdecl) })]
    public static void IndexStrChanged(nint control, uint index, byte* ptr, nuint len, nint user)
    {
        Control? ctrl = null;
        try
        {
            var target = GCHandle.FromIntPtr(user).Target;
            ctrl = target as Control;
            var value = len == 0 ? string.Empty : Encoding.UTF8.GetString(ptr, checked((int)len));
            (target as IIndexStrChanged)?.RaiseIndexStrChanged(index, value);
        }
        catch (Exception ex)
        {
            try
            {
                ctrl?.Tree.Park(ex);
            }
            catch
            {
            }
        }
    }

    public static delegate* unmanaged[Cdecl]<nint, uint, byte*, nuint, nint, void> IndexStrFn => &IndexStrChanged;

    /// <summary>Repl's `on_eval` (prism_eval_fn) — the ONE callback in this ABI that RETURNS data. Writes
    /// the managed handler's result (if any) into the native-owned `out`/`outCap` scratch buffer (the
    /// SAME out-buffer convention `PrismEvalFn`'s Zig doc describes) and reports whether it produced
    /// output.</summary>
    [UnmanagedCallersOnly(CallConvs = new[] { typeof(CallConvCdecl) })]
    public static byte Eval(nint control, byte* inPtr, nuint inLen, byte* out_, nuint outCap, nuint* outLen, nint user)
    {
        Control? ctrl = null;
        try
        {
            var target = GCHandle.FromIntPtr(user).Target;
            ctrl = target as Control;
            var cmd = inLen == 0 ? string.Empty : Encoding.UTF8.GetString(inPtr, checked((int)inLen));
            var result = (target as IEval)?.RaiseEval(cmd);
            if (result is null) return 0;
            var bytes = Encoding.UTF8.GetBytes(result);
            var n = Math.Min(bytes.Length, checked((int)outCap));
            // 01M28K4R6: a raw byte-count truncation can land mid-code-point -- every string crossing
            // this ABI is UTF-8 by contract (c-abi.md §3), and a split sequence handed to the Repl
            // scrollback is invalid UTF-8. Back `n` off to the last code-point boundary <= outCap by
            // walking back over UTF-8 continuation bytes (0b10xxxxxx); `bytes` is always well-formed
            // (produced by `Encoding.UTF8.GetBytes`), so at most 3 steps land on the lead byte / ASCII
            // byte that starts the split sequence, excluding it entirely rather than emitting a partial.
            if (n < bytes.Length)
            {
                while (n > 0 && (bytes[n] & 0xC0) == 0x80) n--;
            }
            for (var i = 0; i < n; i++) out_[i] = bytes[i];
            *outLen = (nuint)n;
            return 1;
        }
        catch (Exception ex)
        {
            try
            {
                ctrl?.Tree.Park(ex);
            }
            catch
            {
            }
            return 0;
        }
    }

    public static delegate* unmanaged[Cdecl]<nint, byte*, nuint, byte*, nuint, nuint*, nint, byte> EvalFn => &Eval;

    // ── ABI major 2 (01M28J4W2): Repl's popup-completion seam ──────────────────────────────────────────

    /// <summary>Repl's `on_candidates` (prism_strlist_fn) — pushes each managed candidate string into the
    /// native-owned PrismStrSink via prism_strsink_push, matching the callback's "1 keep / 0 discard"
    /// contract (c-abi.md §4a). A failed push (a negative status) throws PrismException, which the catch
    /// parks (the calling API rethrows it) and returns 0, discarding the whole list.</summary>
    [UnmanagedCallersOnly(CallConvs = new[] { typeof(CallConvCdecl) })]
    public static byte Candidates(nint control, byte* inPtr, nuint inLen, nint sink, nint user)
    {
        Control? ctrl = null;
        try
        {
            var target = GCHandle.FromIntPtr(user).Target;
            ctrl = target as Control;
            var prefix = inLen == 0 ? string.Empty : Encoding.UTF8.GetString(inPtr, checked((int)inLen));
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
            try
            {
                ctrl?.Tree.Park(ex); // R2: Park can itself throw — see DispatchAction's comment
            }
            catch
            {
            }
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
    {
        Control? ctrl = null;
        try
        {
            var target = GCHandle.FromIntPtr(user).Target;
            ctrl = target as Control;
            var prefix = inLen == 0 ? string.Empty : Encoding.UTF8.GetString(inPtr, checked((int)inLen));
            var result = (target as IComplete)?.RaiseComplete(prefix);
            if (result is null) return 0;
            var bytes = Encoding.UTF8.GetBytes(result);
            var n = Math.Min(bytes.Length, checked((int)outCap));
            // 01M28K4R6-shaped guard (Eval's own comment): never split a UTF-8 code point at the cap.
            if (n < bytes.Length)
            {
                while (n > 0 && (bytes[n] & 0xC0) == 0x80) n--;
            }
            for (var i = 0; i < n; i++) out_[i] = bytes[i];
            *outLen = (nuint)n;
            return 1;
        }
        catch (Exception ex)
        {
            try
            {
                ctrl?.Tree.Park(ex);
            }
            catch
            {
            }
            return 0;
        }
    }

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
