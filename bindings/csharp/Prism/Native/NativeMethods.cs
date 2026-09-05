using System.Reflection;
using System.Runtime.InteropServices;

namespace Prism.Native;

/// <summary>Raw P/Invoke surface over annex/prism/include/prism_c.h — every export bound 1:1, in header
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

    /// <summary>prism_c.h's PRISM_MAX_ACTIONS — the per-control action-slot cap Trampolines.cs mirrors
    /// with exactly this many static UnmanagedCallersOnly methods. Built-ins (a Checkbox's own .toggle)
    /// count against it too.</summary>
    public const int MaxActions = 4;

    /// <summary>prism_c.h's PRISM_ABI_MAJOR — the major version this binding was written against.
    /// prism_abi_version() packs (major &lt;&lt; 16) | minor; only major is gated (c-abi.md §10a).</summary>
    public const uint AbiMajor = 1u;

    /// <summary>The native library's reported minor version, read once at first use. This binding does
    /// not currently probe any optional newer-minor symbol, so it is exposed for callers/diagnostics
    /// only.</summary>
    public static uint AbiMinor { get; private set; }

    static NativeMethods()
    {
        NativeLibrary.SetDllImportResolver(typeof(NativeMethods).Assembly, ResolveLibrary);

        uint raw = prism_abi_version();
        uint major = raw >> 16;
        uint minor = raw & 0xFFFFu;
        AbiMinor = minor;
        if (major != AbiMajor)
        {
            throw new PrismAbiException(major, minor, AbiMajor);
        }
    }

    /// <summary>Load order (task spec): PRISM_C_LIB (a full path) if set, else libprism_c.so /
    /// prism_c.dll / libprism_c.dylib beside this assembly, else default OS probing (returning
    /// IntPtr.Zero falls through to the runtime's normal resolution).</summary>
    private static nint ResolveLibrary(string libraryName, Assembly assembly, DllImportSearchPath? searchPath)
    {
        if (libraryName != LibraryName)
        {
            return 0;
        }

        var envPath = Environment.GetEnvironmentVariable("PRISM_C_LIB");
        if (!string.IsNullOrEmpty(envPath) && File.Exists(envPath) && NativeLibrary.TryLoad(envPath, out var fromEnv))
        {
            return fromEnv;
        }

        var baseDir = AppContext.BaseDirectory;
        string[] candidates = OperatingSystem.IsWindows()
            ? new[] { "prism_c.dll" }
            : OperatingSystem.IsMacOS()
                ? new[] { "libprism_c.dylib" }
                : new[] { "libprism_c.so" };

        foreach (var name in candidates)
        {
            var candidate = Path.Combine(baseDir, name);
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

    // ── controls (slice 1) — constructors return NULL on failure; see prism_tree_last_error ──────
    [LibraryImport(LibraryName)]
    public static partial nint prism_textblock_new(nint t, byte* ptr, nuint len);

    [LibraryImport(LibraryName)]
    public static partial int prism_textblock_set_text(nint c, byte* ptr, nuint len);

    [LibraryImport(LibraryName)]
    public static partial int prism_textblock_get_text(nint c, byte** out_ptr, nuint* out_len);

    [LibraryImport(LibraryName)]
    public static partial int prism_textblock_bind_text(nint c, nint str_sig);

    [LibraryImport(LibraryName)]
    public static partial int prism_textblock_unbind_text(nint c);

    [LibraryImport(LibraryName)]
    public static partial int prism_textblock_set_fg(nint c, byte color);

    [LibraryImport(LibraryName)]
    public static partial nint prism_button_new(nint t, byte* ptr, nuint len);

    [LibraryImport(LibraryName)]
    public static partial int prism_button_on_click(nint c, delegate* unmanaged[Cdecl]<nint, nint, void> fn);

    [LibraryImport(LibraryName)]
    public static partial nint prism_checkbox_new(nint t, byte* ptr, nuint len, byte @checked);

    [LibraryImport(LibraryName)]
    public static partial int prism_checkbox_set_checked(nint c, byte @checked);

    [LibraryImport(LibraryName)]
    public static partial int prism_checkbox_get_checked(nint c, byte* out_checked);

    [LibraryImport(LibraryName)]
    public static partial int prism_checkbox_on_change(nint c, delegate* unmanaged[Cdecl]<nint, byte, nint, void> fn);

    [LibraryImport(LibraryName)]
    public static partial nint prism_stackpanel_new(nint t, byte orientation, nint* children, nuint n);

    [LibraryImport(LibraryName)]
    public static partial nint prism_border_new(nint t, nint child);

    [LibraryImport(LibraryName)]
    public static partial int prism_border_set_fg(nint c, byte color);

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

    // ── the run loop ────────────────────────────────────────────────────────────────────────────
    [LibraryImport(LibraryName)]
    public static partial int prism_tree_run(nint t, nint root, PrismRunOptions* opts);

    /// <summary>Ask a running loop to end after the current iteration. Callable from a callback.
    /// PRISM_ERR_STATE if not running.</summary>
    [LibraryImport(LibraryName)]
    public static partial int prism_tree_request_quit(nint t);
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
    public byte RawArrows;     // terminal: 1 = arrows go to the focused control's on_key, not focus movement
    public fixed byte Pad1[5];
    public byte* QuitKeysPtr;  // terminal: raw bytes that quit the loop. NULL => { 0x03 } (Ctrl-C)
    public nuint QuitKeysLen;
    public byte* TitlePtr;     // native mode window title
    public nuint TitleLen;
    public delegate* unmanaged[Cdecl]<nint, void> OnTick; // prism_tick_fn, may be null; fires on the run thread
    public nint TickUser;
}
