using System.Runtime.ExceptionServices;
using System.Runtime.InteropServices;
using System.Text;
using Prism.Controls;
using Prism.Native;

namespace Prism;

/// <summary>Owns a native PrismTree — every control and signal built against it lives and dies with it.
/// c-abi.md §8: single-threaded, the thread that CREATED the tree is the only one allowed to touch it;
/// every public method here checks that and throws InvalidOperationException otherwise. c-abi.md §4: a
/// managed exception thrown inside a native callback (Button.Clicked, Checkbox.Changed, RunOptions.OnTick)
/// is parked here and rethrown by whichever public method re-entered native code.</summary>
public sealed class PrismTree : IDisposable
{
    // Qualified: Prism.Controls.List (01M1SZMYSK) is ambiguous with System.Collections.Generic.List here
    // (this file `using`s Prism.Controls too).
    private readonly global::System.Collections.Generic.List<GCHandle> _ownedHandles = new();
    private readonly GCHandle _selfHandle;
    private readonly int _creatingThreadId;
    private ExceptionDispatchInfo? _parked;
    private bool _disposed;
    private ushort _lastHeight;
    private byte[] _scratch = new byte[256];

    internal nint Handle { get; private set; }

    /// <summary>The root control passed to Layout/Frame/Semantic/Run. Must be set before any of those
    /// are called (prism_c.h's headless seam and run loop both take a root explicitly).</summary>
    public Control? Root { get; set; }

    /// <summary>True while prism_tree_run has not yet returned (re-entering Run while Running is
    /// PRISM_ERR_STATE at the native layer).</summary>
    public bool Running { get; private set; }

    internal Action? OnTick { get; set; }

    public PrismTree()
    {
        NativeMethods.EnsureLoaded(); // a missing library or ABI major mismatch throws as itself, not a TypeInitializationException
        _creatingThreadId = Environment.CurrentManagedThreadId;
        Handle = NativeMethods.prism_tree_new();
        if (Handle == 0)
        {
            throw new PrismException(PrismStatus.Oom, "prism_tree_new returned NULL");
        }

        // A weak handle: the tree does not need to keep ITSELF alive through this reference, and the
        // reference exists only so the Tick trampoline (fired only while Run is on the stack, i.e. the
        // tree is certainly alive via that very call) can recover the tree from `tick_user`.
        _selfHandle = GCHandle.Alloc(this, GCHandleType.Weak);
        _ownedHandles.Add(_selfHandle);
    }

    /// <summary>R1 (01M1TAHM6C): every Control/Signal member routes through `Tree.CheckThread()` (the
    /// generator's + every frozen template's uniform first line) but NONE of them also called
    /// `ThrowIfDisposed` -- only PrismTree's OWN methods did, explicitly, one call site at a time. So a
    /// Control member invoked after `tree.Dispose()` sailed straight through CheckThread (still the same
    /// thread) into a native call carrying a DANGLING native tree handle. Folding the disposed-check into
    /// CheckThread itself closes every one of those call sites at once, including every future control —
    /// nothing else needs to change, and there is no site to forget. `ThrowIfDisposed` stays `internal`
    /// (not folded away) so it still self-documents as its own check.</summary>
    internal void CheckThread()
    {
        if (Environment.CurrentManagedThreadId != _creatingThreadId)
        {
            throw new InvalidOperationException(
                "PrismTree was accessed from a thread other than the one that created it (c-abi.md §8).");
        }
        ThrowIfDisposed();
    }

    internal bool IsDisposed => _disposed;

    // Depth of the row-style callbacks running FROM a native paint (prism_tree_layout / _frame ...): the paint is walking the tree's
    // surface and pixel session, so anything that would free or replace either is refused (PRISM_ERR_STATE natively; here, before
    // the call, so no managed state is touched either).
    private int _drawDepth;
    internal void EnterDraw() => _drawDepth++;
    internal void ExitDraw() => _drawDepth--;

    /// <summary><see cref="CheckThread"/>, plus: not from inside a RowStyle callback, where the native tree is mid-paint and
    /// Layout / Frame / LayoutPixels / FramePixels / SetFocus / SetSystemColors / Dispose would free or rewrite what it is
    /// drawing. Throws a <see cref="PrismException"/> with <see cref="PrismStatus.State"/>, the code the native export answers.</summary>
    internal void CheckThreadNotDrawing()
    {
        CheckThread();
        if (_drawDepth > 0)
            throw new PrismException(PrismStatus.State, "called from inside a RowStyle callback: the tree is being drawn (c-abi.md §9)");
    }

    /// <summary>Bumped by every LayoutPixels (which may reallocate the surface) and by Dispose; a <see
    /// cref="PixelBuffer"/> is valid only while this equals the value it was taken at.</summary>
    internal int PixelGeneration { get; private set; }

    internal void ThrowIfDisposed()
    {
        if (_disposed) throw new ObjectDisposedException(nameof(PrismTree));
    }

    /// <summary>Registers a GCHandle (a control's self-pin) to be freed when this tree is disposed. Every
    /// Control calls this once, at construction; signals hold no GCHandle.</summary>
    internal void TrackHandle(GCHandle handle) => _ownedHandles.Add(handle);

    // The live Image pixel pins (BindPixels): Dispose unpins whatever is still held, so a host that never
    // disposed its PinnedPixels does not leak the array's pin past the tree (the borrow ends with the tree).
    private readonly global::System.Collections.Generic.List<Prism.Controls.Image.PinnedPixels> _pins = new();
    internal void TrackPin(Prism.Controls.Image.PinnedPixels pin) => _pins.Add(pin);
    internal void UntrackPin(Prism.Controls.Image.PinnedPixels pin) => _pins.Remove(pin);

    /// <summary>Parks the first exception raised inside a native callback; a later park while one is
    /// already pending is dropped (the first cause wins — matching "an exception escaping aborts the
    /// process", we can surface only one exception per re-entrant call anyway).</summary>
    internal void Park(Exception ex) => _parked ??= ExceptionDispatchInfo.Capture(ex);

    /// <summary>Called after every native call that can re-enter managed code. Rethrows (preserving the
    /// original stack trace) exactly once, then clears the park.</summary>
    internal void RethrowIfParked()
    {
        var parked = _parked;
        if (parked is null) return;
        _parked = null;
        parked.Throw();
    }

    internal void RaiseTick() => OnTick?.Invoke();

    /// <summary>Validates a constructor's return handle, throwing a PrismException with the REAL reason
    /// (via prism_tree_last_error) rather than a blind OOM guess. Every Control/Signal constructor in
    /// this assembly routes its native handle through this before handing it to its wrapper.</summary>
    internal static nint CheckHandle(PrismTree tree, nint handle, string what)
    {
        if (handle != 0) return handle;
        int err = NativeMethods.prism_tree_last_error(tree.Handle);
        throw new PrismException(err != 0 ? err : (int)PrismStatus.Oom, $"{what} returned NULL");
    }

    public void Layout(ushort w, ushort h)
    {
        CheckThreadNotDrawing(); // R1: disposal is checked INSIDE CheckThread now (01M1TAHM6C) -- no separate call needed
        if (Root is null) throw new InvalidOperationException("PrismTree.Root must be set before Layout.");
        int status = NativeMethods.prism_tree_layout(Handle, Root.Handle, w, h);
        RethrowIfParked(); // a row-style hook fires while the tree draws (A1): rethrow a parked exception before the status
        PrismException.ThrowIfError(status);
        _lastHeight = h;
    }

    /// <summary>One frame over the last laid-out root. Returns whether anything actually repainted
    /// (nothing does if the tree was clean).</summary>
    public unsafe bool Frame()
    {
        CheckThreadNotDrawing(); // R1: disposal is checked INSIDE CheckThread now (01M1TAHM6C) -- no separate call needed
        byte painted;
        int status = NativeMethods.prism_tree_frame(Handle, &painted);
        // R3 (cabi review 01M1SQ5S3P): rethrow a PARKED exception before checking the native STATUS —
        // Run already has this order right. Checking status first would strand a parked exception
        // (one raised inside a callback THIS call re-entered) into some later, unrelated call whenever
        // the native call also returns a non-OK status.
        RethrowIfParked();
        PrismException.ThrowIfError(status);
        return painted != 0;
    }

    /// <summary>Two-call TOO_SMALL pattern: ask with a scratch buffer, grow exactly to the size the
    /// native side reports, ask again.</summary>
    public unsafe string RowText(ushort y)
    {
        CheckThread(); // R1: disposal is checked INSIDE CheckThread now (01M1TAHM6C) -- no separate call needed

        nuint neededLen;
        int status;
        fixed (byte* p = _scratch)
        {
            status = NativeMethods.prism_tree_row_text(Handle, y, p, (nuint)_scratch.Length, &neededLen);
        }

        if (status == (int)PrismStatus.TooSmall)
        {
            _scratch = new byte[neededLen];
            fixed (byte* p = _scratch)
            {
                status = NativeMethods.prism_tree_row_text(Handle, y, p, (nuint)_scratch.Length, &neededLen);
            }
        }

        PrismException.ThrowIfError(status);
        return Encoding.UTF8.GetString(_scratch, 0, (int)neededLen);
    }

    /// <summary>Every rendered row of the last Layout, joined by '\n'.</summary>
    public string Text()
    {
        var rows = new string[_lastHeight];
        for (ushort y = 0; y < _lastHeight; y++)
        {
            rows[y] = RowText(y);
        }
        return string.Join("\n", rows);
    }

    public unsafe void SetFocus(params Control[] controls)
    {
        CheckThreadNotDrawing(); // R1: disposal is checked INSIDE CheckThread now (01M1TAHM6C) -- no separate call needed
        var handles = new nint[controls.Length];
        for (int i = 0; i < controls.Length; i++) handles[i] = controls[i].Handle;
        fixed (nint* p = handles)
        {
            int status = NativeMethods.prism_tree_set_focus(Handle, p, (nuint)handles.Length);
            RethrowIfParked(); // a focus loss can commit an edit (PropertyGrid): rethrow a parked handler exception before the status
            PrismException.ThrowIfError(status);
        }
    }

    /// <summary>Route one keystroke: a character, or a <see cref="Key"/> constant / <see cref="Key.Chord"/>
    /// (c-abi.md §9, §9j). A control character or an old command code throws <see cref="PrismException"/>
    /// (<see cref="PrismStatus.Arg"/>). An arrow goes to the focused control first and what it answers is the
    /// claim; a declined arrow is kept by a text control, else it moves focus. True for each of those, false
    /// only on an empty ring.</summary>
    public unsafe bool SendKey(uint key)
    {
        CheckThread(); // R1: disposal is checked INSIDE CheckThread now (01M1TAHM6C) -- no separate call needed
        byte consumed;
        int status = NativeMethods.prism_tree_key(Handle, key, &consumed);
        RethrowIfParked(); // R3: before ThrowIfError — see Frame's comment
        PrismException.ThrowIfError(status);
        return consumed != 0;
    }

    // ── the host-embed pixel seam (c-abi.md §9c) — the host owns the window AND the loop ──────────

    /// <summary>Measure + arrange <see cref="Root"/> at <paramref name="width"/> × <paramref
    /// name="height"/> PIXELS and paint it into a tree-owned truecolor surface, through the
    /// native-widget dispatch (beveled pixel widgets — not a cell render scaled up). This is what a host
    /// calls from its resize handler; a size change reallocates the buffer and forces a full repaint, so
    /// any <see cref="PixelBuffer"/> taken before it is stale. Per paint, call <see cref="FramePixels"/>
    /// instead — it is the incremental one.</summary>
    public void LayoutPixels(ushort width, ushort height, PrismTheme theme = PrismTheme.Native)
    {
        CheckThreadNotDrawing();
        if (Root is null) throw new InvalidOperationException("PrismTree.Root must be set before LayoutPixels.");
        PixelGeneration++;
        int status = NativeMethods.prism_tree_layout_px(Handle, Root.Handle, width, height, (byte)theme);
        RethrowIfParked(); // a row-style hook fires while the tree draws (A1)
        PrismException.ThrowIfError(status);
    }

    /// <summary><see cref="LayoutPixels(ushort, ushort, PrismTheme)"/> with the host's OWN palette, box
    /// metrics, DPI and font instead of a bare preset (c-abi.md §9d) — identical in every other respect.
    /// The native options struct is VERSIONED, so a prism release can add a knob here without breaking
    /// this binding. Throws <see cref="PrismStatus.Arg"/> for an unknown theme/font, a FontScale above <see cref="Limits.MaxFontScale"/>,
    /// or a <see cref="PixelOptions.Colors"/> array that is not exactly eight entries.</summary>
    public unsafe void LayoutPixels(ushort width, ushort height, PixelOptions options)
    {
        ArgumentNullException.ThrowIfNull(options);
        CheckThreadNotDrawing();
        if (Root is null) throw new InvalidOperationException("PrismTree.Root must be set before LayoutPixels.");
        if (options.Colors is { } c && c.Length != NativeMethods.PixelColorCount)
            throw new ArgumentException($"PixelOptions.Colors must have exactly {NativeMethods.PixelColorCount} entries (one per role).", nameof(options));

        PixelGeneration++;
        var o = default(PrismPixelOptions);
        o.StructSize = (uint)sizeof(PrismPixelOptions);
        o.Theme = (byte)options.Theme;
        o.Font = (byte)options.Font;
        o.FontScale = options.FontScale;
        o.Dpi = options.Dpi;
        if (options.Colors is { } colors)
        {
            o.Flags |= NativeMethods.PixelOptColors;
            for (int i = 0; i < NativeMethods.PixelColorCount; i++) o.Colors[i] = colors[i];
        }

        if (options.Metrics is { } m)
        {
            o.Flags |= NativeMethods.PixelOptMetrics;
            o.ControlPad = m.ControlPad;
            o.ControlGap = m.ControlGap;
            o.BevelWidth = m.BevelWidth;
            o.BevelDepth = m.BevelDepth;
            o.BorderRadius = m.BorderRadius;
            o.FocusRingInset = m.FocusRingInset;
            o.FocusRingWidth = m.FocusRingWidth;
            o.ButtonPadH = m.ButtonPadH;
            o.ButtonPadV = m.ButtonPadV;
            o.CheckboxBoxPx = m.CheckboxBoxPx;
            o.HoverMix = m.HoverMix;
            o.ScrollbarThick = m.ScrollbarThick;
        }

        int status = NativeMethods.prism_tree_layout_px_opts(Handle, Root.Handle, width, height, &o);
        RethrowIfParked(); // a row-style hook fires while the tree draws (A1)
        PrismException.ThrowIfError(status);
    }

    /// <summary>One incremental frame over the last <see cref="LayoutPixels"/>'d root — the pixel twin
    /// of <see cref="Frame"/>, and what a host's paint/idle handler calls so a repaint is not a full
    /// relayout. Returns whether anything actually repainted (nothing does if the tree was clean, which
    /// is the signal to skip the blit entirely). Throws <see cref="PrismStatus.State"/> before the first
    /// LayoutPixels.</summary>
    public unsafe bool FramePixels()
    {
        CheckThreadNotDrawing();
        byte painted;
        int status = NativeMethods.prism_tree_frame_px(Handle, &painted);
        RethrowIfParked(); // before ThrowIfError — see Frame's comment
        PrismException.ThrowIfError(status);
        return painted != 0;
    }

    /// <summary>Borrow the painted RGBA buffer for the host's own blit. The returned <see
    /// cref="PixelBuffer"/> points at NATIVE memory the tree owns: valid until the next <see
    /// cref="LayoutPixels"/> (which may reallocate) or <see cref="Dispose"/>, and repainted in place by
    /// <see cref="FramePixels"/>. Copy out of it inside that window — <see cref="PixelBuffer.AsSpan"/>
    /// feeds WriteableBitmap.WritePixels / Bitmap.LockBits / Avalonia's WriteableBitmap lock directly.
    /// Throws <see cref="PrismStatus.State"/> before the first LayoutPixels.</summary>
    public unsafe PixelBuffer Pixels()
    {
        CheckThread();
        uint* data;
        uint w, h, pitch;
        PrismException.ThrowIfError(NativeMethods.prism_tree_pixels(Handle, &data, &w, &h, &pitch));
        return new PixelBuffer(this, PixelGeneration, (nint)data, (int)w, (int)h, (int)pitch);
    }

    /// <summary>Route a pointer-down at (x, y) — PIXEL coordinates in the same space <see
    /// cref="LayoutPixels"/> laid the tree out in, so a host passes its client-area mouse coordinate
    /// through unconverted. Overlay entries are consulted top-down first, then the main root; the hit's
    /// Invoke fires cap-checked against <paramref name="caps"/> by the same enforcement an agent's verb
    /// goes through, so a click never bypasses a cap. Returns the control under the point whatever the
    /// invoke outcome, or null if the point missed the tree — a null with a non-empty overlay is the
    /// outside-click a host's own dismiss policy reads.</summary>
    public unsafe Control? PointerDown(ushort x, ushort y, params ushort[] caps)
    {
        CheckThread();
        ThrowIfStreamGesture(nameof(PointerDown));
        nint hit;
        int status;
        fixed (ushort* capsPtr = caps)
        {
            status = NativeMethods.prism_tree_pointer(Handle, x, y, capsPtr, (nuint)caps.Length, &hit);
        }

        RethrowIfParked(); // a click runs a managed callback — park/rethrow before the status, as SendKey does
        PrismException.ThrowIfError(status);
        return ControlFromHandle(hit);
    }

    /// <summary>Route a pointer MOVE at (x, y) — the half of the device that is not a click (c-abi.md
    /// §9d). Same PIXEL space and same forest as <see cref="PointerDown"/>: overlay entries top-down,
    /// then the main root. The hit gains the hovered state bit, the control that had it loses it, and
    /// both are marked visual-dirty so the next <see cref="FramePixels"/> repaints them.
    /// <para><paramref name="changed"/> is true iff the hovered control CHANGED — that flag, not a
    /// coalescing buffer, is prism's answer to a host delivering moves at an arbitrary rate: the route
    /// allocates nothing and invokes nothing, and a move WITHIN one control dirties nothing, so N moves
    /// over one control cost ONE repaint. Rate-limiting stays yours; your message pump already
    /// coalesces, and prism cannot wake itself to flush a deferred move.</para>
    /// <para>Returns the control under the point, or null on a miss. No caps parameter: a move invokes
    /// nothing, so there is nothing to cap-check — which is why this is its own method rather than a
    /// flag on PointerDown. Throws <see cref="PrismStatus.State"/> before the first LayoutPixels.</para>
    /// </summary>
    public unsafe Control? PointerMove(ushort x, ushort y, out bool changed)
    {
        CheckThread();
        ThrowIfStreamGesture(nameof(PointerMove));
        nint hit;
        byte ch;
        int status = NativeMethods.prism_tree_pointer_move(Handle, x, y, &hit, &ch);
        PrismException.ThrowIfError(status);
        changed = ch != 0;
        return ControlFromHandle(hit);
    }

    /// <summary><see cref="PointerMove(ushort, ushort, out bool)"/> for a host that only wants the
    /// hovered target, not the transition flag.</summary>
    public Control? PointerMove(ushort x, ushort y) => PointerMove(x, y, out _);

    /// <summary>Route one PHYSICAL key edge from the host's keyboard (c-abi.md §9e) — what <see
    /// cref="SendKey"/> cannot carry: a key-up, and which key moved rather than what it typed. Returns
    /// true iff a recipient consumed it, in which case the host sends NO translated key for that press;
    /// an up never translates whatever it returns. The pairing table guarantees every consumed down its
    /// up. Tab and Shift-Tab reach only a control that asked for Tab. Throws <see
    /// cref="PrismStatus.State"/> before the first <see cref="LayoutPixels(ushort, ushort, PrismTheme)"/>.
    /// An edge handler may run a managed callback, so a parked exception is rethrown after the call.</summary>
    public unsafe bool KeyEdge(PrismKey key, PrismKeyAction action, PrismMods mods = PrismMods.None)
    {
        CheckThread();
        byte consumed;
        int status = NativeMethods.prism_tree_key_edge(Handle, (byte)key, (byte)action, (byte)mods, &consumed);
        RethrowIfParked();
        PrismException.ThrowIfError(status);
        return consumed != 0;
    }

    /// <summary>Tell the seam whether the host window has keyboard focus (c-abi.md §9e). Passing false
    /// releases every held key (a synthetic up to each consumer) and the pointer — a host that lost focus
    /// never sees the matching ups. Throws <see cref="PrismStatus.State"/> before the first
    /// LayoutPixels.</summary>
    public void HostFocus(bool focused)
    {
        CheckThread();
        int status = NativeMethods.prism_tree_host_focus(Handle, (byte)(focused ? 1 : 0));
        if (status >= 0 && !focused) EndPointerGestures(); // native released them; track that even if a handler threw
        RethrowIfParked();
        PrismException.ThrowIfError(status);
    }

    /// <summary>Hand the focused text control the host IME's composition in progress (c-abi.md §9j). It is drawn at the
    /// caret, underlined, and is never in any text getter. An empty string clears it; send that when the composition
    /// ends or is cancelled, before committing text through <see cref="SendKey"/>. <paramref name="cursor"/> is a UTF-16
    /// index into <paramref name="text"/> (null: at the end). Returns true iff a focused control drew it. Throws <see
    /// cref="PrismStatus.State"/> before the first LayoutPixels.</summary>
    public unsafe bool SetPreedit(string text, int? cursor = null)
    {
        CheckThread();
        ArgumentNullException.ThrowIfNull(text);
        byte[] bytes = System.Text.Encoding.UTF8.GetBytes(text);
        uint start = 0xFFFFFFFFu, end = 0xFFFFFFFFu;
        if (cursor is int c)
        {
            int at = Math.Clamp(c, 0, text.Length);
            if (at > 0 && at < text.Length && char.IsLowSurrogate(text[at])) at--; // never inside a surrogate pair
            start = end = (uint)System.Text.Encoding.UTF8.GetByteCount(text.AsSpan(0, at));
        }
        byte taken;
        int status;
        fixed (byte* p = bytes)
            status = NativeMethods.prism_tree_preedit(Handle, bytes.Length == 0 ? null : p, (nuint)bytes.Length, start, end, &taken);
        PrismException.ThrowIfError(status);
        return taken != 0;
    }

    /// <summary>Report the host's own colours (c-abi.md §9l, ABI 5.3): what <see cref="PrismTheme.System"/> and every
    /// <see cref="Color.SysAccent"/>-family cell colour paint in on the pixel seam (the built-in classic light set until
    /// this is called). Valid before the first LayoutPixels and at any time after; the surface repaints on the next frame
    /// with no layout pass, so call it again whenever the OS theme, high contrast or light/dark changes. A tree on a fixed
    /// theme with no such colour repaints the same pixels.</summary>
    public unsafe void SetSystemColors(SystemColors colors)
    {
        CheckThreadNotDrawing();
        uint* c = stackalloc uint[8] { colors.Bg, colors.Fg, colors.Accent, colors.Danger, colors.Hover, colors.Border, colors.BevelLight, colors.BevelDark };
        byte flags = (byte)((colors.Dark ? 1 : 0) | (colors.HighContrast ? 2 : 0));
        PrismException.ThrowIfError(NativeMethods.prism_tree_set_system_colors(Handle, c, flags));
    }

    /// <summary>The focused text control's caret rect in surface pixels (c-abi.md §9j), where the host places its IME
    /// window; call it after each frame. False (and zeros) when no text control is focused. Throws <see
    /// cref="PrismStatus.State"/> before the first LayoutPixels.</summary>
    public unsafe bool TryGetTextAnchor(out int x, out int y, out int width, out int height)
    {
        CheckThread();
        int ox, oy;
        uint ow, oh;
        byte active;
        int status = NativeMethods.prism_tree_text_anchor(Handle, &ox, &oy, &ow, &oh, &active);
        PrismException.ThrowIfError(status);
        x = ox;
        y = oy;
        width = (int)ow;
        height = (int)oh;
        return active != 0;
    }

    /// <summary>True once after prism committed a composition itself on an internal focus move (c-abi.md §9j): the host
    /// then tells its IME to discard the composition it still holds. False before the first LayoutPixels.</summary>
    public bool TakeCompositionCancel()
    {
        CheckThread();
        return NativeMethods.prism_tree_take_composition_cancel(Handle) != 0;
    }

    /// <summary>Route one event of the host's pointer DEVICE (c-abi.md §9d) — the stream form, for a host
    /// that owns a mouse with buttons and a wheel and would otherwise send only a finished click
    /// (<see cref="PointerDown"/>) and a hover (<see cref="PointerMove(ushort, ushort, out bool)"/>).
    /// <paramref name="x"/>, <paramref name="y"/> are signed PIXELS in the <see cref="LayoutPixels(ushort,
    /// ushort, PrismTheme)"/> space and may be negative or past the surface while a control holds capture.
    /// <paramref name="button"/> is the one a down or up is for; <paramref name="buttons"/> the mask the
    /// host says is held AFTER the event: a move or down whose mask lacks a button prism still holds is the
    /// up the host missed (released outside the window), recovered first as an up that ends the gesture
    /// and completes no click. An unknown tag or mask bit throws <see cref="PrismStatus.Arg"/> and nothing
    /// is routed. <paramref name="caps"/> gate what a click or drag does, as in <see cref="PointerDown"/>.
    /// Leave <paramref name="buttons"/> out and the wrapper tracks the held mask from the stream (a Down adds
    /// its button, an Up removes it); pass it to override. Within one gesture use this stream OR the PointerDown/PointerMove pair, not both. Throws <see
    /// cref="PrismStatus.State"/> before the first LayoutPixels.</summary>
    public unsafe PointerResult PointerEvent(PrismPointerKind kind, int x, int y,
        PrismPointerButton button = PrismPointerButton.Primary, PrismButtons? buttons = null,
        PrismMods mods = PrismMods.None, params ushort[] caps)
    {
        CheckThread();
        // `buttons` null: the mask AFTER this event, tracked here from the stream itself (a down adds its
        // button, an up removes it, a cancel clears) so a plain Down / Move / Up sequence reads as one held
        // button and not as a missed up on the first move. An explicit mask is the host's word and also
        // becomes the tracked state.
        PrismButtons mask = buttons ?? HeldAfter(kind, button);
        uint flags;
        nint hit;
        int status;
        fixed (ushort* capsPtr = caps)
        {
            status = NativeMethods.prism_tree_pointer_event(Handle, (byte)kind, x, y, (byte)button, (byte)mask,
                (byte)mods, capsPtr, (nuint)caps.Length, &flags, &hit);
        }

        // The event was routed (status >= 0), so the native held mask is now `mask` even if a handler it
        // reached threw: track that BEFORE rethrowing, or a throwing Up leaves the mask stale and the next
        // Down ORs onto a button native no longer holds.
        if (status >= 0)
        {
            _heldButtons = mask;
        }

        RethrowIfParked(); // a handler the event reaches may run a managed callback
        PrismException.ThrowIfError(status);
        return new PointerResult((PrismPointerFlags)flags, ControlFromHandle(hit));
    }

    private PrismButtons _heldButtons;

    // c-abi.md §9d: PointerDown/PointerMove (no buttons) and PointerEvent (the stream) are never mixed
    // within one gesture. A stream gesture is the span where a button is held; the legacy pair has no end
    // event (PointerDown is a whole click), so only the legacy calls are refused during a stream gesture.
    internal PrismButtons HeldButtons => _heldButtons;

    private void ThrowIfStreamGesture(string method)
    {
        if (_heldButtons != PrismButtons.None)
        {
            throw new InvalidOperationException(
                $"{method} was called while a PointerEvent gesture holds a button; use the PointerEvent stream or PointerDown/PointerMove within one gesture, not both (c-abi.md §9d).");
        }
    }

    private void EndPointerGestures()
    {
        _heldButtons = PrismButtons.None;
    }

    private PrismButtons HeldAfter(PrismPointerKind kind, PrismPointerButton button)
    {
        PrismButtons bit = button switch
        {
            PrismPointerButton.Primary => PrismButtons.Primary,
            PrismPointerButton.Secondary => PrismButtons.Secondary,
            PrismPointerButton.Middle => PrismButtons.Middle,
            _ => PrismButtons.None,
        };
        return kind switch
        {
            PrismPointerKind.Down => _heldButtons | bit,
            PrismPointerKind.Up => _heldButtons & ~bit,
            PrismPointerKind.Cancel => PrismButtons.None,
            _ => _heldButtons,
        };
    }

    /// <summary>Route one wheel event at (x, y) (c-abi.md §9d). <see cref="PrismWheelUnit.Line"/> and
    /// <see cref="PrismWheelUnit.Page"/> deltas are in 120ths of a unit (a three-line notch is dy = 360),
    /// <see cref="PrismWheelUnit.Pixel"/> in surface pixels; positive dy moves toward later content.
    /// Returns true iff a control moved — the host then suppresses its own scroll; false at every
    /// scroller's limit so the host's page scrolls. An unknown unit or mods bit throws <see
    /// cref="PrismStatus.Arg"/> and delivers nothing.</summary>
    public unsafe bool PointerWheel(int x, int y, int dx, int dy, PrismWheelUnit unit = PrismWheelUnit.Line,
        PrismMods mods = PrismMods.None)
    {
        CheckThread();
        byte consumed;
        int status = NativeMethods.prism_tree_pointer_wheel(Handle, x, y, dx, dy, (byte)unit, (byte)mods, &consumed);
        RethrowIfParked();
        PrismException.ThrowIfError(status);
        return consumed != 0;
    }

    /// <summary>Release everything the pointer and keyboard owe the controls that were told of them (c-abi.md
    /// §9d): a synthetic up to a control holding capture, a leave to the hover, a synthetic key up to each
    /// held key. Call it before rebuilding controls in place and when the window loses a capture it never
    /// reported. Idempotent. Throws <see cref="PrismStatus.State"/> before the first LayoutPixels.</summary>
    public void ReleaseInput()
    {
        CheckThread();
        int status = NativeMethods.prism_tree_release_input(Handle);
        if (status >= 0) EndPointerGestures(); // native released them; track that even if a handler threw
        RethrowIfParked();
        PrismException.ThrowIfError(status);
    }

    /// <summary>Whether a secondary press released over what it hit makes the context request (c-abi.md §9h, ABI
    /// 4.8). On by default, for a host that forwards only the buttons. A host that sends its toolkit's own context
    /// event (WinForms' <c>ContextMenu</c> / WPF's <c>ContextMenuOpening</c>) as <see
    /// cref="PrismPointerKind.Context"/> and still forwards the right button turns it off, so one right-click is one
    /// request. Holds across every later LayoutPixels and may be set before the first.</summary>
    public void SetContextSynthesis(bool on)
    {
        CheckThread();
        PrismException.ThrowIfError(NativeMethods.prism_tree_set_context_synthesis(Handle, on ? (byte)1 : (byte)0));
    }

    // ── overlay layer (01M1TT62Z) — float a control subtree ABOVE the main tree, hit-tested first ──

    /// <summary>Push <paramref name="control"/> onto the top of the overlay stack at absolute rect
    /// (x, y, w, h) — it becomes the visually-topmost, first-hit-tested, first-key-routed entry.
    /// Throws <see cref="PrismStatus.Full"/> beyond <see cref="NativeMethods.MaxOverlays"/>
    /// concurrently-open entries, and <see cref="PrismStatus.State"/> if the control is already an entry
    /// (remove it first to reopen elsewhere). A host driving its own pointer source routes clicks through <see
    /// cref="PointerDown"/> (which consults this stack top-down first), or builds its own routing atop
    /// <see cref="HitTestOverlay"/>/<see cref="OverlayTop"/>/<see cref="OverlayIsEmpty"/> when it wants
    /// to decide the outside-click itself — the layer is a pure mechanism, never the policy.</summary>
    public void PushOverlay(Control control, ushort x, ushort y, ushort w, ushort h)
    {
        CheckThread();
        ArgumentNullException.ThrowIfNull(control);
        PrismException.ThrowIfError(NativeMethods.prism_tree_overlay_push(Handle, control.Handle, x, y, w, h));
    }

    /// <summary>Pop the topmost overlay entry (close the most-recently-opened popup). Throws <see
    /// cref="PrismStatus.State"/> if the overlay stack is empty.</summary>
    public void PopOverlay()
    {
        CheckThread();
        PrismException.ThrowIfError(NativeMethods.prism_tree_overlay_pop(Handle));
    }

    /// <summary>True iff no overlay entry is currently open.</summary>
    public unsafe bool OverlayIsEmpty()
    {
        CheckThread();
        byte v;
        PrismException.ThrowIfError(NativeMethods.prism_tree_overlay_is_empty(Handle, &v));
        return v != 0;
    }

    /// <summary>The topmost overlay entry's managed wrapper (the popup that owns the keyboard /
    /// dismisses first on Escape), or null if the overlay stack is empty.</summary>
    public Control? OverlayTop()
    {
        CheckThread();
        return ControlFromHandle(NativeMethods.prism_tree_overlay_top(Handle));
    }

    /// <summary>Hit-test the overlay stack top-down at (x, y): the topmost entry covering the point
    /// wins, or null if the point misses every overlay. Requires a completed Layout/Frame (entries are
    /// arranged during render).</summary>
    public Control? HitTestOverlay(ushort x, ushort y)
    {
        CheckThread();
        return ControlFromHandle(NativeMethods.prism_tree_overlay_hit_test(Handle, x, y));
    }

    /// <summary>Recovers the managed wrapper for a native control handle via its stored `user` GCHandle
    /// — every <see cref="Control"/> constructor pins itself there (Control.cs' `prism_control_set_user`
    /// call), so this is the SAME registry, not a new one. Null for a NULL handle or one with no `user`
    /// (shouldn't happen for a handle this assembly created, but defensive rather than an unchecked cast
    /// crossing a native boundary).</summary>
    private unsafe Control? ControlFromHandle(nint handle)
    {
        if (handle == 0) return null;
        nint user;
        PrismException.ThrowIfError(NativeMethods.prism_control_get_user(handle, &user));
        if (user == 0) return null;
        return GCHandle.FromIntPtr(user).Target as Control;
    }

    /// <summary>The cap-gated semantic projection of Root for a viewer holding <paramref
    /// name="caps"/>, via the same two-call TOO_SMALL pattern as RowText. Open overlay entries (a context
    /// menu, the Repl's completion popup) follow Root's subtree, each behind a layer record. Byte 0 of the stream is a
    /// PRISM_SEM_FLAG_* bitset, parsed into <see cref="SemanticResult.Flags"/> for convenience; byte 1 is
    /// the stream's format version (<see cref="SemanticResult.WireVersion"/> — check it before
    /// hand-parsing); <see cref="SemanticResult.Bytes"/> is the full stream for hand-parsing events.</summary>
    public unsafe SemanticResult Semantic(params ushort[] caps)
    {
        CheckThread(); // R1: disposal is checked INSIDE CheckThread now (01M1TAHM6C) -- no separate call needed
        if (Root is null) throw new InvalidOperationException("PrismTree.Root must be set before Semantic.");

        var buf = new byte[256];
        nuint neededLen;
        int status;
        fixed (ushort* capsPtr = caps)
        fixed (byte* bufPtr = buf)
        {
            status = NativeMethods.prism_tree_semantic(Handle, Root.Handle, capsPtr, (nuint)caps.Length, bufPtr, (nuint)buf.Length, &neededLen);
        }

        if (status == (int)PrismStatus.TooSmall)
        {
            buf = new byte[neededLen];
            fixed (ushort* capsPtr = caps)
            fixed (byte* bufPtr = buf)
            {
                status = NativeMethods.prism_tree_semantic(Handle, Root.Handle, capsPtr, (nuint)caps.Length, bufPtr, (nuint)buf.Length, &neededLen);
            }
        }

        PrismException.ThrowIfError(status);
        var bytes = (int)neededLen == buf.Length ? buf : buf[..(int)neededLen];
        var flags = bytes.Length > 0 ? (SemanticFlags)bytes[0] : SemanticFlags.None;
        return new SemanticResult(flags, bytes);
    }

    /// <summary>Blocks until the program quits (terminal: a quit key / unclaimed Esc /
    /// RequestQuit; native: window closed / RequestQuit). Rethrows any exception parked by a callback
    /// (Button.Clicked, Checkbox.Changed, OnTick) fired during the run.</summary>
    public unsafe void Run(RunOptions options)
    {
        CheckThread(); // R1: disposal is checked INSIDE CheckThread now (01M1TAHM6C) -- no separate call needed
        if (Root is null) throw new InvalidOperationException("PrismTree.Root must be set before Run.");
        ArgumentNullException.ThrowIfNull(options);

        OnTick = options.OnTick;
        var titleBytes = Encoding.UTF8.GetBytes(options.Title ?? string.Empty);
        var quitKeys = options.QuitKeys; // null => native default (Ctrl-C); non-null (even empty) overrides it
        Span<byte> stackByte = stackalloc byte[1]; // the non-null pointer an empty QuitKeys needs (RunOptions.ToNative)

        int status;
        Running = true;
        try
        {
            fixed (byte* titlePtr = titleBytes)
            fixed (byte* quitKeysPtr = quitKeys)
            {
                var opts = options.ToNative(stackByte, titlePtr, titleBytes.Length, quitKeysPtr, GCHandle.ToIntPtr(_selfHandle));
                status = NativeMethods.prism_tree_run(Handle, Root.Handle, &opts);
            }
        }
        finally
        {
            Running = false;
        }

        RethrowIfParked();
        PrismException.ThrowIfError(status);
    }

    /// <summary>Asks a running loop to end after the current iteration. Callable from a callback
    /// (Button.Clicked, Checkbox.Changed, OnTick) fired during Run. Throws PrismStatus.State if the
    /// tree is not currently running.</summary>
    public void RequestQuit()
    {
        CheckThread(); // R1: disposal is checked INSIDE CheckThread now (01M1TAHM6C) -- no separate call needed
        PrismException.ThrowIfError(NativeMethods.prism_tree_request_quit(Handle));
    }

    /// <summary>Puts <paramref name="text"/> on the OS clipboard of the host running this tree's loop (Windows
    /// CF_UNICODETEXT, the terminal's OSC 52, the browser's clipboard). Call it from a callback (a key, a click,
    /// OnTick) fired during Run. Unsupported when no running host has a clipboard (not running, a headless seam, a
    /// pixel host); Failed when the host has one and the write did not happen. Ok means a native clipboard confirmed
    /// it; Sent means a request went out that nothing can confirm (a terminal's OSC 52, which a legacy console or a tmux
    /// without set-clipboard drops silently, or the browser's async write), so word it "sent", not "copied".
    /// (c-abi.md §9g)</summary>
    public unsafe ClipboardResult SetClipboardText(string text)
    {
        CheckThread();
        ArgumentNullException.ThrowIfNull(text);
        var bytes = System.Text.Encoding.UTF8.GetBytes(text);
        int status;
        byte sent = 0;
        fixed (byte* p = bytes)
        {
            status = NativeMethods.prism_clipboard_set_text_ex(p, (nuint)bytes.Length, &sent);
        }
        if (status == 0) return sent != 0 ? ClipboardResult.Sent : ClipboardResult.Ok;
        if (status == (int)PrismStatus.Unsupported) return ClipboardResult.Unsupported;
        if (status == (int)PrismStatus.Io) return ClipboardResult.Failed;
        throw new PrismException(status);
    }

    /// <summary>Frees every control, signal, and buffer this tree owns. If prism_tree_run is on the
    /// stack or a callback is in flight, the native side REFUSES (PRISM_ERR_STATE) and frees nothing —
    /// this is surfaced as an InvalidOperationException rather than silently leaking or (worse) freeing
    /// the tree out from under its own running loop. In that case the tree is still fully alive and
    /// usable; Dispose may be called again later (e.g. after Run returns).</summary>
    public void Dispose()
    {
        if (_disposed) return;
        CheckThreadNotDrawing(); // R4 (cabi review 01M1SQ5S3P): every other public method here checks this

        if (Handle != 0)
        {
            int status = NativeMethods.prism_tree_destroy(Handle);
            if (status == (int)PrismStatus.State)
            {
                throw new InvalidOperationException(
                    "PrismTree.Dispose was called while prism_tree_run is on the stack or a callback is in flight; " +
                    "dispose after Run returns (nothing was freed).");
            }
            PrismException.ThrowIfError(status);
            Handle = 0;
        }

        _disposed = true;
        PixelGeneration++;
        foreach (var pin in _pins.ToArray()) pin.Release(unbind: false); // native memory is gone: just unpin
        _pins.Clear();
        foreach (var handle in _ownedHandles)
        {
            if (handle.IsAllocated) handle.Free();
        }
        _ownedHandles.Clear();

        GC.SuppressFinalize(this);
    }
}
