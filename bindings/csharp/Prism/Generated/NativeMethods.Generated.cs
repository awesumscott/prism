using System.Runtime.InteropServices;

namespace Prism.Native;

/// <summary>GENERATED (c-abi.md §12) from src/cabi/spec.zig by tools/gen-cabi.zig — every
/// per-control P/Invoke declaration, INCLUDING the five slice-1 controls (regenerated
/// symbol-for-symbol). `zig build cabi-check` fails the build if this file drifts from a fresh
/// run. Do not hand-edit; edit spec.zig and regenerate.</summary>
internal static unsafe partial class NativeMethods
{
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

    [LibraryImport(LibraryName)]
    public static partial nint prism_avatar_new(nint t, byte* ptr, nuint len);

    [LibraryImport(LibraryName)]
    public static partial nint prism_spinner_new(nint t);

    [LibraryImport(LibraryName)]
    public static partial nint prism_progressbar_new(nint t, byte* ptr, nuint len);

    [LibraryImport(LibraryName)]
    public static partial int prism_progressbar_set_value(nint c, float v);

    [LibraryImport(LibraryName)]
    public static partial int prism_progressbar_bind_value(nint c, nint sig);

    [LibraryImport(LibraryName)]
    public static partial int prism_progressbar_unbind_value(nint c);

    [LibraryImport(LibraryName)]
    public static partial nint prism_slider_new(nint t, float min, float max, float step, float value);

    [LibraryImport(LibraryName)]
    public static partial int prism_slider_set_value(nint c, float v);

    [LibraryImport(LibraryName)]
    public static partial int prism_slider_bind_value(nint c, nint sig);

    [LibraryImport(LibraryName)]
    public static partial int prism_slider_unbind_value(nint c);

    [LibraryImport(LibraryName)]
    public static partial int prism_slider_on_change(nint c, delegate* unmanaged[Cdecl]<nint, float, nint, void> fn);

    [LibraryImport(LibraryName)]
    public static partial nint prism_scrollbar_new(nint t, byte orientation);

    [LibraryImport(LibraryName)]
    public static partial int prism_scrollbar_set_value(nint c, float v);

    [LibraryImport(LibraryName)]
    public static partial int prism_scrollbar_bind_value(nint c, nint sig);

    [LibraryImport(LibraryName)]
    public static partial int prism_scrollbar_unbind_value(nint c);

    [LibraryImport(LibraryName)]
    public static partial int prism_scrollbar_on_change(nint c, delegate* unmanaged[Cdecl]<nint, float, nint, void> fn);

    [LibraryImport(LibraryName)]
    public static partial nint prism_stepper_new(nint t, uint step_count, uint current);

    [LibraryImport(LibraryName)]
    public static partial int prism_stepper_set_current(nint c, uint v);

    [LibraryImport(LibraryName)]
    public static partial int prism_stepper_bind_step(nint c, nint sig);

    [LibraryImport(LibraryName)]
    public static partial int prism_stepper_unbind_step(nint c);

    [LibraryImport(LibraryName)]
    public static partial int prism_stepper_on_change(nint c, delegate* unmanaged[Cdecl]<nint, uint, nint, void> fn);

    [LibraryImport(LibraryName)]
    public static partial nint prism_calendar_new(nint t, ushort year, byte month);

    [LibraryImport(LibraryName)]
    public static partial int prism_calendar_bind_day(nint c, nint sig);

    [LibraryImport(LibraryName)]
    public static partial int prism_calendar_unbind_day(nint c);

    [LibraryImport(LibraryName)]
    public static partial nint prism_groupbox_new(nint t, byte* ptr, nuint len, nint child);

    [LibraryImport(LibraryName)]
    public static partial nint prism_mount_new(nint t, nint child);

    [LibraryImport(LibraryName)]
    public static partial int prism_mount_set_child(nint c, nint v);

    [LibraryImport(LibraryName)]
    public static partial nint prism_canvas_new(nint t, nint* children, nuint n);

    [LibraryImport(LibraryName)]
    public static partial nint prism_splitview_new(nint t, nint first, nint second);

    [LibraryImport(LibraryName)]
    public static partial int prism_splitview_set_ratio(nint c, float v);

    [LibraryImport(LibraryName)]
    public static partial nint prism_windowleaf_new(nint t, uint handle, uint incarnation);

    [LibraryImport(LibraryName)]
    public static partial nint prism_tag_new(nint t, byte* ptr, nuint len);

    [LibraryImport(LibraryName)]
    public static partial nint prism_separator_new(nint t, byte orientation);

}
