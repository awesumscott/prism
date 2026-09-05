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
    /// with exactly this many static UnmanagedCallersOnly methods.</summary>
    public const int MaxActions = 4;

    /// <summary>prism_c.h's PRISM_ABI_VERSION — the version this binding was written against.</summary>
    public const uint AbiVersion = 1u;

    static NativeMethods()
    {
        NativeLibrary.SetDllImportResolver(typeof(NativeMethods).Assembly, ResolveLibrary);

        uint actual = prism_abi_version();
        if (actual != AbiVersion)
        {
            throw new PrismAbiException(actual, AbiVersion);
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

    // ── tree lifecycle ──────────────────────────────────────────────────────────────────────────
    [LibraryImport(LibraryName)]
    public static partial nint prism_tree_new();

    [LibraryImport(LibraryName)]
    public static partial void prism_tree_destroy(nint tree);

    [LibraryImport(LibraryName)]
    public static partial uint prism_abi_version();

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

    [LibraryImport(LibraryName)]
    public static partial int prism_control_set_observe_cap(nint c, ushort cap, byte tombstone);

    [LibraryImport(LibraryName)]
    public static partial int prism_control_add_action(nint c, byte verb, ushort cap, delegate* unmanaged[Cdecl]<nint, nint, void> fn);

    [LibraryImport(LibraryName)]
    public static partial int prism_control_invoke(nint c, byte verb, ushort* caps, nuint n);

    [LibraryImport(LibraryName)]
    public static partial int prism_control_rect(nint c, ushort* x, ushort* y, ushort* w, ushort* h);

    // ── controls (slice 1) ──────────────────────────────────────────────────────────────────────
    [LibraryImport(LibraryName)]
    public static partial nint prism_textblock_new(nint t, byte* ptr, nuint len);

    [LibraryImport(LibraryName)]
    public static partial int prism_textblock_set_text(nint c, byte* ptr, nuint len);

    [LibraryImport(LibraryName)]
    public static partial int prism_textblock_get_text(nint c, byte** out_ptr, nuint* out_len);

    [LibraryImport(LibraryName)]
    public static partial int prism_textblock_bind_text(nint c, nint str_sig);

    [LibraryImport(LibraryName)]
    public static partial int prism_textblock_unbind(nint c);

    [LibraryImport(LibraryName)]
    public static partial nint prism_button_new(nint t, byte* ptr, nuint len);

    [LibraryImport(LibraryName)]
    public static partial int prism_button_on_click(nint c, delegate* unmanaged[Cdecl]<nint, nint, void> fn);

    [LibraryImport(LibraryName)]
    public static partial nint prism_checkbox_new(nint t, byte* ptr, nuint len, byte @checked);

    [LibraryImport(LibraryName)]
    public static partial int prism_checkbox_set(nint c, byte @checked);

    [LibraryImport(LibraryName)]
    public static partial int prism_checkbox_get(nint c, byte* out_checked);

    [LibraryImport(LibraryName)]
    public static partial int prism_checkbox_on_change(nint c, delegate* unmanaged[Cdecl]<nint, byte, nint, void> fn);

    [LibraryImport(LibraryName)]
    public static partial nint prism_stackpanel_new(nint t, byte orientation, nint* children, nuint n);

    [LibraryImport(LibraryName)]
    public static partial nint prism_border_new(nint t, nint child);

    // ── signals (fixed instantiation set: str / bool / i32 / f32) ──────────────────────────────
    [LibraryImport(LibraryName)]
    public static partial nint prism_signal_str_new(nint t, byte* ptr, nuint len);

    [LibraryImport(LibraryName)]
    public static partial int prism_signal_str_set(nint s, byte* ptr, nuint len);

    [LibraryImport(LibraryName)]
    public static partial int prism_signal_str_get(nint s, byte** out_ptr, nuint* out_len);

    [LibraryImport(LibraryName)]
    public static partial nint prism_signal_bool_new(nint t, byte v);

    [LibraryImport(LibraryName)]
    public static partial int prism_signal_bool_set(nint s, byte v);

    [LibraryImport(LibraryName)]
    public static partial int prism_signal_bool_get(nint s, byte* out_v);

    [LibraryImport(LibraryName)]
    public static partial nint prism_signal_i32_new(nint t, int v);

    [LibraryImport(LibraryName)]
    public static partial int prism_signal_i32_set(nint s, int v);

    [LibraryImport(LibraryName)]
    public static partial int prism_signal_i32_get(nint s, int* out_v);

    [LibraryImport(LibraryName)]
    public static partial nint prism_signal_f32_new(nint t, float v);

    [LibraryImport(LibraryName)]
    public static partial int prism_signal_f32_set(nint s, float v);

    [LibraryImport(LibraryName)]
    public static partial int prism_signal_f32_get(nint s, float* out_v);

    // ── the headless seam (c-abi.md §9) ─────────────────────────────────────────────────────────
    [LibraryImport(LibraryName)]
    public static partial int prism_tree_layout(nint t, nint root, ushort w, ushort h);

    [LibraryImport(LibraryName)]
    public static partial int prism_tree_frame(nint t);

    [LibraryImport(LibraryName)]
    public static partial int prism_tree_row_text(nint t, ushort y, byte* buf, nuint cap, nuint* out_len);

    [LibraryImport(LibraryName)]
    public static partial int prism_tree_set_focus(nint t, nint* controls, nuint n);

    [LibraryImport(LibraryName)]
    public static partial int prism_tree_key(nint t, uint key, byte* out_consumed);

    [LibraryImport(LibraryName)]
    public static partial int prism_tree_semantic(nint t, nint root, ushort* caps, nuint n, byte* buf, nuint cap, nuint* out_len);

    // ── the run loop ────────────────────────────────────────────────────────────────────────────
    [LibraryImport(LibraryName)]
    public static partial int prism_tree_run(nint t, nint root, PrismRunOptions* opts);
}

/// <summary>Mirrors prism_c.h's `PrismRunOptions` exactly: field order and types as declared, natural
/// padding (no explicit Pack — the C struct has none, and picking one would silently diverge on a
/// platform where the natural alignment differs).</summary>
[StructLayout(LayoutKind.Sequential)]
internal unsafe struct PrismRunOptions
{
    public byte Mode;                                              // enum prism_run_mode
    public ushort Width;
    public ushort Height;
    public byte* TitlePtr;
    public nuint TitleLen;
    public delegate* unmanaged[Cdecl]<nint, void> OnTick;           // prism_tick_fn, may be null
    public nint TickUser;
}
