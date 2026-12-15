using System.Reflection;
using System.Runtime.InteropServices;

namespace Prism.Native;

/// <summary>Raw P/Invoke surface over include/prism_c.h — every export bound 1:1, in header
/// order, with the header's own name. No marshalling: every parameter/return type here is blittable
/// (byte, ushort, uint, int, nuint, nint, pointers, function pointers), so LibraryImport never falls
/// back to a runtime marshalling stub (DisableRuntimeMarshallingAttribute on the assembly makes that a
/// compile-time guarantee, not just a convention). Handles (PrismTree*/PrismControl*/PrismSignal*) cross
/// as `nint`; the typed wrappers in Prism.Controls / Prism.Signals / PrismTree own the type safety.
///
/// Do not call these directly outside Prism — go through PrismTree / Control / the *Signal wrappers,
/// which own thread-affinity checks, exception parking, and buffer growth (the TOO_SMALL pattern).</summary>
internal static unsafe partial class NativeMethods
{
    private const string LibraryName = "prism_c";

    private static uint _nativeAbiMinor;

    /// <summary>The native library's reported minor version, read once at first use.</summary>
    public static uint NativeAbiMinor
    {
        get
        {
            EnsureLoaded();
            return _nativeAbiMinor;
        }
    }

    // The load and the major check run here, not in a static constructor: a throwing static constructor
    // surfaces as TypeInitializationException on first use and again on every later one. A Lazy caches the
    // exception and rethrows the SAME unwrapped PrismAbiException / DllNotFoundException, which is what a
    // caller catches.
    private static readonly Lazy<bool> Loaded = new(() =>
    {
        CheckAbi(prism_abi_version());
        return true;
    });

    /// <summary>Gates a packed prism_abi_version() value: the major must equal <see cref="AbiMajor"/> and the
    /// minor must be at least <see cref="AbiMinor"/> (the generated declarations bind exports a lower minor
    /// lacks, and would fail later as an EntryPointNotFoundException). <paramref name="requiredMinor"/> is
    /// a test seam; callers pass nothing.</summary>
    internal static void CheckAbi(uint raw, uint requiredMinor = AbiMinor)
    {
        uint major = raw >> 16;
        uint minor = raw & 0xFFFFu;
        if (major != AbiMajor || minor < requiredMinor)
        {
            throw new PrismAbiException(major, minor, AbiMajor, requiredMinor);
        }

        _nativeAbiMinor = minor;
    }

    /// <summary>Loads the native library and checks its ABI major, once. Throws <see
    /// cref="PrismAbiException"/> or <see cref="DllNotFoundException"/> as themselves, and again on every
    /// call after the first failure. <see cref="PrismTree"/>'s constructor calls it first.</summary>
    internal static void EnsureLoaded() => _ = Loaded.Value;

    static NativeMethods()
    {
        NativeLibrary.SetDllImportResolver(typeof(NativeMethods).Assembly, ResolveLibrary);
    }

    /// <summary>The native library's file name on this OS — the name the Zig build installs, and the
    /// name the NuGet package's runtimes/&lt;rid&gt;/native folder carries.</summary>
    internal static string NativeFileName =>
        OperatingSystem.IsWindows() ? "prism_c.dll"
        : OperatingSystem.IsMacOS() ? "libprism_c.dylib"
        : "libprism_c.so";

    /// <summary>The RIDs whose runtimes/&lt;rid&gt;/native folder this process would accept, most specific
    /// first. <see cref="RuntimeInformation.RuntimeIdentifier"/> can be a distro-qualified RID
    /// (e.g. "ubuntu.24.04-x64") on some hosts, so the portable "&lt;os&gt;-&lt;arch&gt;" form the package
    /// actually ships under is always tried as well.</summary>
    internal static IEnumerable<string> RuntimeIdentifiers()
    {
        var reported = RuntimeInformation.RuntimeIdentifier;
        if (!string.IsNullOrEmpty(reported))
        {
            yield return reported;
        }

        var os = OperatingSystem.IsWindows() ? "win" : OperatingSystem.IsMacOS() ? "osx" : "linux";
        var arch = RuntimeInformation.ProcessArchitecture switch
        {
            Architecture.X64 => "x64",
            Architecture.X86 => "x86",
            Architecture.Arm64 => "arm64",
            Architecture.Arm => "arm",
            _ => null,
        };
        if (arch is not null)
        {
            var portable = $"{os}-{arch}";
            if (portable != reported)
            {
                yield return portable;
            }
        }
    }

    /// <summary>Every path this resolver tries under <paramref name="baseDir"/>, in order. Exposed (and
    /// asserted in Prism.Tests) because the NuGet package's layout is DEFINED as what this returns: the
    /// pack step lays the natives out at runtimes/&lt;rid&gt;/native so that these paths find them, rather
    /// than laying them out by convention and hoping the resolver agrees (01M1TT63W).</summary>
    internal static IEnumerable<string> ProbePaths(string baseDir)
    {
        var name = NativeFileName;
        // Flattened beside the assembly: a `dotnet publish -r <rid>` (self-contained or not) copies the
        // package's native here, and so does a hand-copy during development.
        yield return Path.Combine(baseDir, name);
        // The package layout itself. A RID-agnostic `dotnet build` copies runtimes/<rid>/native/<file>
        // into the output directory as that SUBTREE — it does not flatten it — so the probe above misses
        // it, and the layout the package ships is reachable from here only by walking it.
        // MEASURED, so it is not overclaimed: with this loop removed, a `dotnet build` consumer of the
        // package still resolves the native, because the .NET host's own deps.json-driven probing finds
        // the same file. What this loop buys is that the SHIPPED LAYOUT IS RESOLVED BY THIS RESOLVER
        // rather than by host machinery the package does not control — it needs no deps.json beside the
        // app, which an xcopy of an output tree, a single-file bundle, or a plugin
        // AssemblyLoadContext may not have. It is also what lets Prism.Tests assert that the package's
        // paths and the resolver's paths are the same strings (NativeResolverTests).
        foreach (var rid in RuntimeIdentifiers())
        {
            yield return Path.Combine(baseDir, "runtimes", rid, "native", name);
        }
    }

    /// <summary>PRISM_C_LIB's value, loaded: 0 when it is unset or empty, the handle when it loads. A value
    /// that is set but names a missing file, or one that does not load, throws <see
    /// cref="DllNotFoundException"/> naming the path, rather than falling through to the probe paths and
    /// loading some other (stale) library the caller did not ask for.</summary>
    internal static nint LoadFromEnvPath(string? envPath)
    {
        if (string.IsNullOrEmpty(envPath))
        {
            return 0;
        }

        if (!File.Exists(envPath))
        {
            throw new DllNotFoundException($"PRISM_C_LIB is set to '{envPath}', which does not exist.");
        }

        if (!NativeLibrary.TryLoad(envPath, out var handle))
        {
            throw new DllNotFoundException($"PRISM_C_LIB is set to '{envPath}', which exists but did not load as a native library.");
        }

        return handle;
    }

    /// <summary>Load order: PRISM_C_LIB (a full path) if set, else each of <see cref="ProbePaths"/> under
    /// this assembly's directory, else default OS probing (returning IntPtr.Zero falls through to the
    /// runtime's normal resolution, which is what resolves a package reference through deps.json).</summary>
    private static nint ResolveLibrary(string libraryName, Assembly assembly, DllImportSearchPath? searchPath)
    {
        if (libraryName != LibraryName)
        {
            return 0;
        }

        var fromEnv = LoadFromEnvPath(Environment.GetEnvironmentVariable("PRISM_C_LIB"));
        if (fromEnv != 0)
        {
            return fromEnv;
        }

        foreach (var candidate in ProbePaths(AppContext.BaseDirectory))
        {
            if (File.Exists(candidate) && NativeLibrary.TryLoad(candidate, out var handle))
            {
                return handle;
            }
        }

        return 0; // fall through to default probing
    }

    // ── library ──────────────────────────────────────────────────────────────────────────────────
    [LibraryImport(LibraryName)]
    public static partial uint prism_abi_version();

    // ── tree lifecycle ──────────────────────────────────────────────────────────────────────────
    [LibraryImport(LibraryName)]
    public static partial nint prism_tree_new();

    /// <summary>Frees every control, signal, and buffer the tree owns. Returns PRISM_ERR_STATE (and
    /// frees nothing) while prism_tree_run is on the stack or a callback is in flight.</summary>
    [LibraryImport(LibraryName)]
    public static partial int prism_tree_destroy(nint tree);

    /// <summary>The status behind the most recent NULL-returning constructor on this tree; PRISM_OK if
    /// none. Cleared by the next successful constructor.</summary>
    [LibraryImport(LibraryName)]
    public static partial int prism_tree_last_error(nint tree);

    // ── generic control surface (any kind) ──────────────────────────────────────────────────────
    [LibraryImport(LibraryName)]
    public static partial int prism_control_set_user(nint c, nint user);

    [LibraryImport(LibraryName)]
    public static partial int prism_control_get_user(nint c, nint* out_user);

    [LibraryImport(LibraryName)]
    public static partial int prism_control_set_role(nint c, byte role);

    /// <summary>The per-instance style override, valid on every kind (A1, ABI 5.3). A <c>prism_color</c> / <c>prism_elevation</c> byte; 0 unsets.</summary>
    [LibraryImport(LibraryName)]
    public static partial int prism_control_set_fg(nint c, byte color);

    [LibraryImport(LibraryName)]
    public static partial int prism_control_set_bg(nint c, byte color);

    [LibraryImport(LibraryName)]
    public static partial int prism_control_set_elevation(nint c, byte elevation);

    [LibraryImport(LibraryName)]
    public static partial int prism_control_set_mnemonics(nint c, byte on);

    /// <summary>The copy chord on a List, TableView or TreeView (PRISM_ERR_KIND elsewhere): the mode, the writer, the result hook,
    /// and the row-style hook.</summary>
    [LibraryImport(LibraryName)]
    public static partial int prism_control_set_copy(nint c, byte mode);

    [LibraryImport(LibraryName)]
    public static partial int prism_control_on_copy(nint c, delegate* unmanaged[Cdecl]<nint, nint, nint, void> fn);

    [LibraryImport(LibraryName)]
    public static partial int prism_copy_put(nint @out, byte* ptr, nuint len);

    [LibraryImport(LibraryName)]
    public static partial int prism_control_on_copied(nint c, delegate* unmanaged[Cdecl]<nint, byte, nint, void> fn);

    [LibraryImport(LibraryName)]
    public static partial int prism_control_on_row_style(nint c, delegate* unmanaged[Cdecl]<nint, uint, Trampolines.PrismStyle*, nint, void> fn);

    [LibraryImport(LibraryName)]
    public static partial int prism_tabcontrol_set_selected_tab_style(nint c, byte fg, byte bg);

    [LibraryImport(LibraryName)]
    public static partial int prism_control_set_name(nint c, byte* ptr, nuint len);

    [LibraryImport(LibraryName)]
    public static partial int prism_control_set_id(nint c, byte* ptr, nuint len);

    /// <summary>PRISM_STATE_* bits; repaints.</summary>
    [LibraryImport(LibraryName)]
    public static partial int prism_control_set_state(nint c, byte state_bits);

    [LibraryImport(LibraryName)]
    public static partial int prism_control_set_observe_cap(nint c, ushort cap, byte tombstone);

    /// <summary>`fn` may be NULL (a cap-gated, discoverable action with no handler). Re-registering a
    /// built-in verb (e.g. a Checkbox's own Toggle) is PRISM_ERR_ARG.</summary>
    [LibraryImport(LibraryName)]
    public static partial int prism_control_add_action(nint c, byte verb, ushort cap, delegate* unmanaged[Cdecl]<nint, nint, void> fn);

    /// <summary>The cap-set the control itself presents when the user activates it (Enter/Space/click).
    /// Copied.</summary>
    [LibraryImport(LibraryName)]
    public static partial int prism_control_set_invoke_caps(nint c, ushort* caps, nuint n);

    [LibraryImport(LibraryName)]
    public static partial int prism_control_invoke(nint c, byte verb, ushort* caps, nuint n);

    [LibraryImport(LibraryName)]
    public static partial int prism_control_rect(nint c, ushort* x, ushort* y, ushort* w, ushort* h);

    /// <summary>Tag's second ctor variant (class D, 01M1ST0E4): a closable chip whose close callback is
    /// registered in the control's action slot 0 at CONSTRUCTION (the keyboard path and Invoke read that one table) —
    /// `fn` cannot be registered later the way Checkbox.Changed's lazy EnsureRegistered can. Hand export beside the
    /// mechanical `prism_tag_new`; needs no new Kind.</summary>
    [LibraryImport(LibraryName)]
    public static partial nint prism_tag_new_closable(nint t, byte* ptr, nuint len, ushort cap, delegate* unmanaged[Cdecl]<nint, nint, void> fn);

    /// <summary>Smaller class-C omissions (01M1SZMYSK) — hand exports beside an already-mechanical
    /// spec.zig entry (completionpopup/statusbar/propertygrid), exactly like prism_tag_new_closable
    /// above.</summary>
    [LibraryImport(LibraryName)]
    public static partial int prism_completionpopup_on_accept(nint c, delegate* unmanaged[Cdecl]<nint, byte*, nuint, nint, void> fn);

    [LibraryImport(LibraryName)]
    public static partial nint prism_statusbar_new_widths(nint t, byte** panesPtrs, nuint* panesLens, nuint panesN, ushort* widths, nuint widthsN);

    [LibraryImport(LibraryName)]
    public static partial int prism_propertygrid_set_selected(nint c, byte hasValue, uint idx);

    [LibraryImport(LibraryName)]
    public static partial int prism_propertygrid_on_commit(nint c, delegate* unmanaged[Cdecl]<nint, uint, byte*, nuint, nint, void> fn);

    /// <summary>ABI major 2 (c-abi.md §4a): push one string into a variable-count-result sink from inside
    /// the one callback that received it. Copies `ptr[..len]` in immediately (never a borrowed pointer
    /// past this call).</summary>
    [LibraryImport(LibraryName)]
    public static partial int prism_strsink_push(nint sink, byte* ptr, nuint len);

    // ── controls (slice 1 + new) — GENERATED, see Generated/NativeMethods.Generated.cs ────────────

    // ── signals (fixed instantiation set: str / u8 / u32 / f32 — no bool or i32, census 2026-09-05) ─
    [LibraryImport(LibraryName)]
    public static partial nint prism_signal_str_new(nint t, byte* ptr, nuint len);

    [LibraryImport(LibraryName)]
    public static partial int prism_signal_str_set(nint s, byte* ptr, nuint len);

    [LibraryImport(LibraryName)]
    public static partial int prism_signal_str_get(nint s, byte** out_ptr, nuint* out_len);

    [LibraryImport(LibraryName)]
    public static partial nint prism_signal_u8_new(nint t, byte v);

    [LibraryImport(LibraryName)]
    public static partial int prism_signal_u8_set(nint s, byte v);

    [LibraryImport(LibraryName)]
    public static partial int prism_signal_u8_get(nint s, byte* out_v);

    [LibraryImport(LibraryName)]
    public static partial nint prism_signal_u32_new(nint t, uint v);

    [LibraryImport(LibraryName)]
    public static partial int prism_signal_u32_set(nint s, uint v);

    [LibraryImport(LibraryName)]
    public static partial int prism_signal_u32_get(nint s, uint* out_v);

    [LibraryImport(LibraryName)]
    public static partial nint prism_signal_f32_new(nint t, float v);

    [LibraryImport(LibraryName)]
    public static partial int prism_signal_f32_set(nint s, float v);

    [LibraryImport(LibraryName)]
    public static partial int prism_signal_f32_get(nint s, float* out_v);

    // ── the headless seam (c-abi.md §9) ─────────────────────────────────────────────────────────
    [LibraryImport(LibraryName)]
    public static partial int prism_tree_layout(nint t, nint root, ushort w, ushort h);

    /// <summary>*out_painted (may be NULL) = 1 if anything repainted.</summary>
    [LibraryImport(LibraryName)]
    public static partial int prism_tree_frame(nint t, byte* out_painted);

    [LibraryImport(LibraryName)]
    public static partial int prism_tree_row_text(nint t, ushort y, byte* buf, nuint cap, nuint* out_len);

    [LibraryImport(LibraryName)]
    public static partial int prism_tree_set_focus(nint t, nint* controls, nuint n);

    [LibraryImport(LibraryName)]
    public static partial int prism_tree_key(nint t, uint key, byte* out_consumed);

    /// <summary>buf[0] = PRISM_SEM_FLAG_* bits; at most PRISM_SEMANTIC_MAX_EVENTS events.</summary>
    [LibraryImport(LibraryName)]
    public static partial int prism_tree_semantic(nint t, nint root, ushort* caps, nuint n, byte* buf, nuint cap, nuint* out_len);

    // ── the host-embed pixel seam (c-abi.md §9c) — the host owns the window and the loop ─────────
    [LibraryImport(LibraryName)]
    public static partial int prism_tree_layout_px(nint t, nint root, ushort w, ushort h, byte theme);

    /// <summary>*out_painted (may be NULL) = 1 if anything repainted.</summary>
    [LibraryImport(LibraryName)]
    public static partial int prism_tree_frame_px(nint t, byte* out_painted);

    /// <summary>Borrows the painted RGBA buffer (0x00RRGGBB). Valid until the next
    /// prism_tree_layout_px — which may reallocate — or prism_tree_destroy.</summary>
    [LibraryImport(LibraryName)]
    public static partial int prism_tree_pixels(nint t, uint** out_pixels, uint* out_w, uint* out_h, uint* out_pitch);

    /// <summary>*out_hit = the control under (x, y) whatever the invoke outcome, or NULL on a miss.</summary>
    [LibraryImport(LibraryName)]
    public static partial int prism_tree_pointer(nint t, ushort x, ushort y, ushort* caps, nuint n, nint* out_hit);

    // ── the pointer half that is not a click, and a caller's own theme (c-abi.md §9d, ABI 4.2) ────
    /// <summary>Route a pointer MOVE: the hit gains the hovered state bit, the control that had it
    /// loses it, both are marked visual-dirty. *out_changed (may be NULL) = 1 iff the hovered control
    /// CHANGED; *out_hit (may be NULL) = the control under the point, or NULL on a miss. No caps: a
    /// move invokes nothing.</summary>
    [LibraryImport(LibraryName)]
    public static partial int prism_tree_pointer_move(nint t, ushort x, ushort y, nint* out_hit, byte* out_changed);

    /// <summary>prism_tree_key_edge — one PHYSICAL key edge (c-abi.md §9e). *out_consumed = 1 iff a
    /// recipient took it. An unknown key/action tag or mod bit is PRISM_ERR_ARG; PRISM_ERR_STATE before
    /// the first prism_tree_layout_px.</summary>
    [LibraryImport(LibraryName)]
    public static partial int prism_tree_key_edge(nint t, byte key, byte action, byte mods, byte* out_consumed);

    /// <summary>prism_tree_host_focus — focused = 0 releases every held key and the pointer.</summary>
    [LibraryImport(LibraryName)]
    public static partial int prism_tree_host_focus(nint t, byte focused);

    /// <summary>prism_tree_preedit — the host IME's composition in progress (c-abi.md §9j, ABI 5.1). len = 0 clears;
    /// start &gt; end is PRISM_ERR_ARG; *out_taken (may be NULL) = 1 iff a focused control drew it.</summary>
    [LibraryImport(LibraryName)]
    public static partial int prism_tree_preedit(nint t, byte* ptr, nuint len, uint cursorStart, uint cursorEnd, byte* outTaken);

    /// <summary>prism_tree_text_anchor — the focused text control's caret rect in surface pixels (c-abi.md §9j).</summary>
    [LibraryImport(LibraryName)]
    public static partial int prism_tree_text_anchor(nint t, int* outX, int* outY, uint* outW, uint* outH, byte* outActive);

    /// <summary>prism_tree_take_composition_cancel — 1 once after prism committed a composition on an internal focus move.</summary>
    [LibraryImport(LibraryName)]
    public static partial byte prism_tree_take_composition_cancel(nint t);

    /// <summary>prism_tree_set_system_colors — the host's own colours for the pixel seam (c-abi.md §9l, ABI 5.3):
    /// <c>colors</c> points at 8 <c>uint</c> 0x00RRGGBB (bg, fg, accent, danger, hover, border, bevel light, bevel dark);
    /// <c>flags</c> bit 0 dark, bit 1 high contrast. An unknown flag bit is PRISM_ERR_ARG.</summary>
    [LibraryImport(LibraryName)]
    public static partial int prism_tree_set_system_colors(nint t, uint* colors, byte flags);

    /// <summary>prism_tree_pointer_event — one event of the pointer device (c-abi.md §9d, ABI 4.4). An unknown
    /// kind/button or unknown buttons/mods bit is PRISM_ERR_ARG and nothing is routed; *out_flags are
    /// PRISM_POINTER_* bits; out_hit may be null.</summary>
    [LibraryImport(LibraryName)]
    public static partial int prism_tree_pointer_event(nint t, byte kind, int x, int y, byte button, byte buttons, byte mods, ushort* caps, nuint n, uint* out_flags, nint* out_hit);

    /// <summary>prism_tree_pointer_wheel — *out_consumed = 1 iff a control moved. An unknown unit or mods bit
    /// is PRISM_ERR_ARG.</summary>
    [LibraryImport(LibraryName)]
    public static partial int prism_tree_pointer_wheel(nint t, int x, int y, int dx, int dy, byte unit, byte mods, byte* out_consumed);

    /// <summary>prism_tree_release_input — a synthetic up to a capturing control, a leave to the hover, a
    /// synthetic key up to each held key.</summary>
    [LibraryImport(LibraryName)]
    public static partial int prism_tree_release_input(nint t);

    /// <summary>prism_tree_set_context_synthesis (ABI 4.8) — whether the router makes the context request from the
    /// secondary button (on nonzero, the default) or leaves it to PRISM_POINTER_KIND_CONTEXT (0).</summary>
    [LibraryImport(LibraryName)]
    public static partial int prism_tree_set_context_synthesis(nint t, byte on);

    /// <summary>prism_image_set_pixels — BORROWS `len` uint32 (0x00RRGGBB, row-major) until the next
    /// set/clear or the tree's destroy. PRISM_ERR_ARG for w or h zero, w * h &gt; len, or misalignment.</summary>
    [LibraryImport(LibraryName)]
    public static partial int prism_image_set_pixels(nint img, uint* pixels, nuint len, ushort w, ushort h);

    /// <summary>prism_image_clear_pixels — drop the borrowed source.</summary>
    [LibraryImport(LibraryName)]
    public static partial int prism_image_clear_pixels(nint img);

    /// <summary>prism_tree_layout_px with a caller-supplied palette, box metrics, DPI and font.
    /// `opts` is required; an unrecognized StructSize is PRISM_ERR_ARG.</summary>
    [LibraryImport(LibraryName)]
    public static partial int prism_tree_layout_px_opts(nint t, nint root, ushort w, ushort h, PrismPixelOptions* opts);

    // ── overlay layer (01M1TT62Z) — float a control subtree ABOVE the main tree, hit-tested first ─
    // prism_tree_overlay_push: PRISM_ERR_FULL beyond PRISM_MAX_OVERLAYS entries, PRISM_ERR_STATE if `c` is already an entry.
    [LibraryImport(LibraryName)]
    public static partial int prism_tree_overlay_push(nint t, nint c, ushort x, ushort y, ushort w, ushort h);

    [LibraryImport(LibraryName)]
    public static partial int prism_tree_overlay_pop(nint t);

    [LibraryImport(LibraryName)]
    public static partial int prism_tree_overlay_is_empty(nint t, byte* out_v);

    [LibraryImport(LibraryName)]
    public static partial nint prism_tree_overlay_top(nint t);

    [LibraryImport(LibraryName)]
    public static partial nint prism_tree_overlay_hit_test(nint t, ushort x, ushort y);

    // ── the run loop ────────────────────────────────────────────────────────────────────────────
    [LibraryImport(LibraryName)]
    public static partial int prism_tree_run(nint t, nint root, PrismRunOptions* opts);

    /// <summary>Ask a running loop to end after the current iteration. Callable from a callback.
    /// PRISM_ERR_STATE if not running.</summary>
    [LibraryImport(LibraryName)]
    public static partial int prism_tree_request_quit(nint t);

    /// <summary>Put UTF-8 text on the OS clipboard of the host running the loop (c-abi.md §9g). Process-wide;
    /// call it on the run thread. PRISM_ERR_UNSUPPORTED when no running host has a clipboard.</summary>
    [LibraryImport(LibraryName)]
    public static partial int prism_clipboard_set_text(byte* text, nuint len);

    /// <summary>prism_clipboard_set_text that also reports, in *outSent, whether the OK was only an unconfirmed
    /// request (1: OSC 52, the browser) or a native clipboard's confirmation (0). ABI 4.11.</summary>
    [LibraryImport(LibraryName)]
    public static partial int prism_clipboard_set_text_ex(byte* text, nuint len, byte* outSent);
}

/// <summary>Mirrors prism_c.h's `PrismRunOptions` exactly: field order and types as declared. No
/// explicit Pack — natural alignment on x86-64 reproduces the header's documented offsets (struct_size@0
/// mode@4 width@6 height@8 raw_arrows@10 quit_keys_ptr@16 quit_keys_len@24 title_ptr@32 title_len@40
/// on_tick@48 tick_user@56, sizeof 64); Prism.Tests asserts sizeof == 64 on 64-bit so a silent alignment
/// divergence fails loud. Zero the struct, then set StructSize = (uint)sizeof(PrismRunOptions) — the
/// library rejects an unrecognized size with PRISM_ERR_ARG.</summary>
[StructLayout(LayoutKind.Sequential)]
internal unsafe struct PrismRunOptions
{
    public uint StructSize;
    public byte Mode;          // enum prism_run_mode
    public byte Pad0;
    public ushort Width;
    public ushort Height;
    public byte RawArrows;     // terminal: 1 = arrows go to the focused control's on_keystroke, not focus movement
    public fixed byte Pad1[5];
    public byte* QuitKeysPtr;  // terminal: raw bytes that quit the loop. NULL => { 0x03 } (Ctrl-C)
    public nuint QuitKeysLen;
    public byte* TitlePtr;     // native mode window title
    public nuint TitleLen;
    public delegate* unmanaged[Cdecl]<nint, void> OnTick; // prism_tick_fn, may be null; fires on the run thread
    public nint TickUser;
}

/// <summary>Mirrors prism_c.h's PrismPixelOptions exactly (c-abi.md §9d): field order and types as
/// declared, natural alignment reproducing the header's offsets (struct_size@0 flags@4 theme@8 font@9
/// font_scale@10 dpi@12 colors@16 control_pad@48 bevel_depth@68 hover_mix@69, sizeof 72). It holds no pointer and no
/// size_t, so that layout is the same on every target — Prism.Tests asserts sizeof == 72 so a silent
/// alignment divergence fails loud. Zero the struct, then set StructSize = (uint)sizeof(PrismPixelOptions);
/// the library rejects an unrecognized size with PRISM_ERR_ARG, which is what makes a later field
/// additive rather than an ABI break.</summary>
[StructLayout(LayoutKind.Sequential)]
internal unsafe struct PrismPixelOptions
{
    public uint StructSize;
    public uint Flags;           // NativeMethods.PixelOpt* bitset
    public byte Theme;           // enum prism_theme — the BASE preset
    public byte Font;            // enum prism_font
    public byte FontScale;       // 1..NativeMethods.MaxFontScale; 0 reads as 1
    public byte Pad0;
    public ushort Dpi;           // 0 => 96 (unscaled)
    public ushort Pad1;
    public fixed uint Colors[NativeMethods.PixelColorCount]; // 0x00RRGGBB, in ColorToken order
    public ushort ControlPad;
    public ushort ControlGap;
    public ushort BevelWidth;
    public ushort BorderRadius;
    public ushort FocusRingInset;
    public ushort FocusRingWidth;
    public ushort ButtonPadH;
    public ushort ButtonPadV;
    public ushort CheckboxBoxPx;
    public ushort ScrollbarThick;
    public byte BevelDepth;      // a MODE (0 = solid, 1 = gradient), never rescaled by Dpi
    public byte HoverMix;        // over 255; 0 = no hover face
    public byte Pad2A;
}
