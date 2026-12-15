using System.Runtime.InteropServices;

namespace Prism.Native;

/// <summary>GENERATED (c-abi.md §12) from src/cabi/spec.zig by tools/gen-cabi.zig — every
/// per-control P/Invoke declaration, INCLUDING the five slice-1 controls (regenerated
/// symbol-for-symbol). `zig build cabi-check` fails the build if this file drifts from a fresh
/// run. Do not hand-edit; edit spec.zig and regenerate.</summary>
internal static unsafe partial class NativeMethods
{
    /// <summary>prism_c.h's PRISM_ABI_MINOR — the minor this binding's declarations were generated
    /// against. A native library reporting a lower minor lacks exports this file binds, so
    /// EnsureLoaded rejects it (c-abi.md §10a).</summary>
    public const uint AbiMinor = 3u;

    /// <summary>prism_c.h's PRISM_ABI_MAJOR — the major version this binding was generated against. prism_abi_version() packs
    /// (major &lt;&lt; 16) | minor; the major must match exactly (c-abi.md §10a).</summary>
    public const uint AbiMajor = 5u;

    /// <summary>prism_c.h's PRISM_MAX_ACTIONS — the per-control action-slot cap Trampolines.cs mirrors with exactly this many static UnmanagedCallersOnly methods. Built-ins (a Checkbox's own .toggle) count against it too.</summary>
    public const int MaxActions = 4;

    /// <summary>prism_c.h's PRISM_MAX_OVERLAYS — the OverlayLayer's fixed stack-depth cap. prism_tree_overlay_push returns PRISM_ERR_FULL beyond this many concurrently-open entries.</summary>
    public const int MaxOverlays = 8;

    /// <summary>prism_c.h's PRISM_PIXEL_OPT_COLORS — PrismPixelOptions.Flags: the Colors group is filled in. An unknown bit is PRISM_ERR_ARG.</summary>
    public const uint PixelOptColors = 0x01;

    /// <summary>prism_c.h's PRISM_PIXEL_OPT_METRICS — PrismPixelOptions.Flags: the box-metrics group is filled in.</summary>
    public const uint PixelOptMetrics = 0x02;

    /// <summary>prism_c.h's PRISM_MAX_FONT_SCALE — PrismPixelOptions.FontScale's cap.</summary>
    public const byte MaxFontScale = 4;

    /// <summary>prism_c.h's PRISM_PIXEL_COLORS — the role colors in PrismPixelOptions.Colors, one per color token.</summary>
    public const int PixelColorCount = 8;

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
    public static partial int prism_textblock_set_wrap(nint c, byte on);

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

    [LibraryImport(LibraryName)]
    public static partial nint prism_badge_new(nint t, byte* ptr, nuint len);

    [LibraryImport(LibraryName)]
    public static partial nint prism_tooltip_new(nint t, byte* ptr, nuint len);

    [LibraryImport(LibraryName)]
    public static partial nint prism_numericupdown_new(nint t, float min, float max, float step, float value);

    [LibraryImport(LibraryName)]
    public static partial int prism_numericupdown_set_value(nint c, float v);

    [LibraryImport(LibraryName)]
    public static partial int prism_numericupdown_bind_value(nint c, nint sig);

    [LibraryImport(LibraryName)]
    public static partial int prism_numericupdown_unbind_value(nint c);

    [LibraryImport(LibraryName)]
    public static partial int prism_numericupdown_on_change(nint c, delegate* unmanaged[Cdecl]<nint, float, nint, void> fn);

    [LibraryImport(LibraryName)]
    public static partial nint prism_pagination_new(nint t, uint page_count, uint current);

    [LibraryImport(LibraryName)]
    public static partial int prism_pagination_set_page(nint c, uint v);

    [LibraryImport(LibraryName)]
    public static partial int prism_pagination_bind_page(nint c, nint sig);

    [LibraryImport(LibraryName)]
    public static partial int prism_pagination_unbind_page(nint c);

    [LibraryImport(LibraryName)]
    public static partial int prism_pagination_on_change(nint c, delegate* unmanaged[Cdecl]<nint, uint, nint, void> fn);

    [LibraryImport(LibraryName)]
    public static partial nint prism_datepicker_new(nint t, ushort year, byte month, byte day);

    [LibraryImport(LibraryName)]
    public static partial nint prism_card_new(nint t, byte* ptr, nuint len, nint child);

    [LibraryImport(LibraryName)]
    public static partial nint prism_expander_new(nint t, byte* ptr, nuint len, nint content);

    [LibraryImport(LibraryName)]
    public static partial nint prism_popup_new(nint t, nint child);

    [LibraryImport(LibraryName)]
    public static partial nint prism_dockpanel_new(nint t, nint* children, nuint n);

    [LibraryImport(LibraryName)]
    public static partial nint prism_uniformgrid_new(nint t, nint* children, nuint n);

    [LibraryImport(LibraryName)]
    public static partial nint prism_wrappanel_new(nint t, nint* children, nuint n);

    [LibraryImport(LibraryName)]
    public static partial nint prism_rebar_new(nint t, nint* children, nuint n);

    [LibraryImport(LibraryName)]
    public static partial nint prism_toolbar_new(nint t, nint* children, nuint n);

    [LibraryImport(LibraryName)]
    public static partial nint prism_tilebox_new(nint t, byte orientation);

    [LibraryImport(LibraryName)]
    public static partial nint prism_image_new(nint t, byte* ptr, nuint len);

    [LibraryImport(LibraryName)]
    public static partial nint prism_timepicker_new(nint t, byte hour, byte minute);

    [LibraryImport(LibraryName)]
    public static partial int prism_timepicker_set_hour(nint c, byte v);

    [LibraryImport(LibraryName)]
    public static partial int prism_timepicker_set_minute(nint c, byte v);

    [LibraryImport(LibraryName)]
    public static partial int prism_timepicker_bind_hour(nint c, nint sig);

    [LibraryImport(LibraryName)]
    public static partial int prism_timepicker_unbind_hour(nint c);

    [LibraryImport(LibraryName)]
    public static partial int prism_timepicker_bind_minute(nint c, nint sig);

    [LibraryImport(LibraryName)]
    public static partial int prism_timepicker_unbind_minute(nint c);

    [LibraryImport(LibraryName)]
    public static partial int prism_timepicker_on_change(nint c, delegate* unmanaged[Cdecl]<nint, byte, byte, nint, void> fn);

    [LibraryImport(LibraryName)]
    public static partial nint prism_colorpicker_new(nint t, byte selected);

    [LibraryImport(LibraryName)]
    public static partial int prism_colorpicker_on_change(nint c, delegate* unmanaged[Cdecl]<nint, byte, nint, void> fn);

    [LibraryImport(LibraryName)]
    public static partial nint prism_combobox_new(nint t, byte* ptr, nuint len, byte** itemsPtrs, nuint* itemsLens, nuint itemsN);

    [LibraryImport(LibraryName)]
    public static partial int prism_combobox_set_index(nint c, uint v);

    [LibraryImport(LibraryName)]
    public static partial int prism_combobox_bind_index(nint c, nint sig);

    [LibraryImport(LibraryName)]
    public static partial int prism_combobox_unbind_index(nint c);

    [LibraryImport(LibraryName)]
    public static partial int prism_combobox_on_change(nint c, delegate* unmanaged[Cdecl]<nint, uint, nint, void> fn);

    [LibraryImport(LibraryName)]
    public static partial nint prism_completionpopup_new(nint t, byte** candidatesPtrs, nuint* candidatesLens, nuint candidatesN);

    [LibraryImport(LibraryName)]
    public static partial nint prism_statusbar_new(nint t, byte** panesPtrs, nuint* panesLens, nuint panesN);

    [LibraryImport(LibraryName)]
    public static partial nint prism_propertygrid_new(nint t, PrismPropertyRow* rows, nuint rowsN);

    [LibraryImport(LibraryName)]
    public static partial nint prism_richtext_new(nint t, PrismRichTextRun* runs, nuint runsN);

    [LibraryImport(LibraryName)]
    public static partial int prism_richtext_set_wrap(nint c, byte v);

    [LibraryImport(LibraryName)]
    public static partial nint prism_tabcontrol_new(nint t, PrismTabPage* pages, nuint pagesN);

    [LibraryImport(LibraryName)]
    public static partial int prism_tabcontrol_set_selected(nint c, uint v);

    [LibraryImport(LibraryName)]
    public static partial int prism_tabcontrol_bind_selected(nint c, nint sig);

    [LibraryImport(LibraryName)]
    public static partial int prism_tabcontrol_unbind_selected(nint c);

    [LibraryImport(LibraryName)]
    public static partial nint prism_grid_new(nint t, PrismGridTrack* cols, nuint colsN, PrismGridTrack* rows, nuint rowsN, nint* children, nuint n, PrismGridPos* placement, nuint placementN);

    [LibraryImport(LibraryName)]
    public static partial nint prism_textinput_new(nint t);

    [LibraryImport(LibraryName)]
    public static partial int prism_textinput_set_text(nint c, byte* ptr, nuint len);

    [LibraryImport(LibraryName)]
    public static partial int prism_textinput_get_text(nint c, byte** out_ptr, nuint* out_len);

    [LibraryImport(LibraryName)]
    public static partial int prism_textinput_bind_output(nint c, nint str_sig);

    [LibraryImport(LibraryName)]
    public static partial int prism_textinput_unbind_output(nint c);

    [LibraryImport(LibraryName)]
    public static partial int prism_textinput_on_change(nint c, delegate* unmanaged[Cdecl]<nint, byte*, nuint, nint, void> fn);

    [LibraryImport(LibraryName)]
    public static partial int prism_textinput_on_submit(nint c, delegate* unmanaged[Cdecl]<nint, byte*, nuint, nint, void> fn);

    [LibraryImport(LibraryName)]
    public static partial int prism_textinput_set_mask(nint c, byte mask);

    [LibraryImport(LibraryName)]
    public static partial int prism_textinput_set_fg(nint c, byte color);

    [LibraryImport(LibraryName)]
    public static partial nint prism_textarea_new(nint t);

    [LibraryImport(LibraryName)]
    public static partial int prism_textarea_set_text(nint c, byte* ptr, nuint len);

    [LibraryImport(LibraryName)]
    public static partial int prism_textarea_get_text(nint c, byte** out_ptr, nuint* out_len);

    [LibraryImport(LibraryName)]
    public static partial int prism_textarea_bind_output(nint c, nint str_sig);

    [LibraryImport(LibraryName)]
    public static partial int prism_textarea_unbind_output(nint c);

    [LibraryImport(LibraryName)]
    public static partial int prism_textarea_on_change(nint c, delegate* unmanaged[Cdecl]<nint, byte*, nuint, nint, void> fn);

    [LibraryImport(LibraryName)]
    public static partial int prism_textarea_set_follow_tail(nint c, byte follow_tail);

    [LibraryImport(LibraryName)]
    public static partial int prism_textarea_set_read_only(nint c, byte read_only);

    [LibraryImport(LibraryName)]
    public static partial int prism_textarea_append_line(nint c, byte* ptr, nuint len);
    [LibraryImport(LibraryName)]
    public static partial nint prism_console_new(nint t);

    [LibraryImport(LibraryName)]
    public static partial int prism_console_append(nint c, byte* ptr, nuint len);

    [LibraryImport(LibraryName)]
    public static partial int prism_console_appendline(nint c, byte* ptr, nuint len);

    [LibraryImport(LibraryName)]
    public static partial int prism_console_line_count(nint c, uint* out_count);

    [LibraryImport(LibraryName)]
    public static partial int prism_console_get_line(nint c, uint index, byte** out_ptr, nuint* out_len);

    [LibraryImport(LibraryName)]
    public static partial int prism_console_flush(nint c);

    [LibraryImport(LibraryName)]
    public static partial int prism_console_scroll_up(nint c, uint n);

    [LibraryImport(LibraryName)]
    public static partial int prism_console_scroll_down(nint c, uint n);

    [LibraryImport(LibraryName)]
    public static partial int prism_console_set_prompt(nint c, byte* ptr, nuint len);

    [LibraryImport(LibraryName)]
    public static partial int prism_console_on_submit(nint c, delegate* unmanaged[Cdecl]<nint, byte*, nuint, nint, void> fn);

    [LibraryImport(LibraryName)]
    public static partial nint prism_repl_new(nint t);

    [LibraryImport(LibraryName)]
    public static partial int prism_repl_append(nint c, byte* ptr, nuint len);

    [LibraryImport(LibraryName)]
    public static partial int prism_repl_appendline(nint c, byte* ptr, nuint len);

    [LibraryImport(LibraryName)]
    public static partial int prism_repl_line_count(nint c, uint* out_count);

    [LibraryImport(LibraryName)]
    public static partial int prism_repl_set_prompt(nint c, byte* ptr, nuint len);

    [LibraryImport(LibraryName)]
    public static partial int prism_repl_hist_count(nint c, uint* out_count);

    [LibraryImport(LibraryName)]
    public static partial int prism_repl_get_hist(nint c, uint index, byte** out_ptr, nuint* out_len);

    [LibraryImport(LibraryName)]
    public static partial int prism_repl_bind_output(nint c, nint str_sig);

    [LibraryImport(LibraryName)]
    public static partial int prism_repl_unbind_output(nint c);

    [LibraryImport(LibraryName)]
    public static partial int prism_repl_on_eval(nint c, delegate* unmanaged[Cdecl]<nint, byte*, nuint, byte*, nuint, nuint*, nint, byte> fn);

    [LibraryImport(LibraryName)]
    public static partial int prism_repl_on_candidates(nint c, delegate* unmanaged[Cdecl]<nint, byte*, nuint, nint, nint, byte> fn);

    [LibraryImport(LibraryName)]
    public static partial nint prism_repl_popup(nint c);

    [LibraryImport(LibraryName)]
    public static partial int prism_repl_on_complete(nint c, delegate* unmanaged[Cdecl]<nint, byte*, nuint, byte*, nuint, nuint*, nint, byte> fn);

    [LibraryImport(LibraryName)]
    public static partial int prism_repl_key(nint c, uint key, byte* out_consumed);

    [LibraryImport(LibraryName)]
    public static partial nint prism_radiobutton_new(nint t, byte* ptr, nuint len, uint index, nint group);

    [LibraryImport(LibraryName)]
    public static partial int prism_radiobutton_on_change(nint c, delegate* unmanaged[Cdecl]<nint, uint, nint, void> fn);

    [LibraryImport(LibraryName)]
    public static partial int prism_radiobutton_set_fg(nint c, byte color);

    [LibraryImport(LibraryName)]
    public static partial nint prism_remotepane_new(nint t, uint handle, ushort* caps, nuint n);

    [LibraryImport(LibraryName)]
    public static partial int prism_remotepane_set_projection(nint c, byte* ptr, nuint len);

    [LibraryImport(LibraryName)]
    public static partial int prism_remotepane_is_truncated(nint c, byte* out_truncated);

    [LibraryImport(LibraryName)]
    public static partial nint prism_scrollviewer_new(nint t, nint child);

    [LibraryImport(LibraryName)]
    public static partial int prism_scrollviewer_set_scroll(nint c, ushort x, ushort y);

    [LibraryImport(LibraryName)]
    public static partial int prism_scrollviewer_ensure_visible(nint c, ushort y, ushort h);

    [LibraryImport(LibraryName)]
    public static partial int prism_scrollviewer_set_show_scrollbar(nint c, byte show);

    [LibraryImport(LibraryName)]
    public static partial nint prism_accordion_new(nint t, PrismSectionDesc* sections, nuint sectionsN, byte singleExpand);

    [LibraryImport(LibraryName)]
    public static partial int prism_accordion_toggle(nint c, uint index);

    [LibraryImport(LibraryName)]
    public static partial int prism_accordion_expanded(nint c, uint index, byte* out_expanded);

    [LibraryImport(LibraryName)]
    public static partial nint prism_treeview_new(nint t, PrismTreeNodeDesc* nodes, nuint nodesN);

    [LibraryImport(LibraryName)]
    public static partial int prism_treeview_set_cursor(nint c, uint rowIndex);

    [LibraryImport(LibraryName)]
    public static partial int prism_treeview_row_count(nint c, uint* outCount);

    [LibraryImport(LibraryName)]
    public static partial int prism_treeview_key(nint c, uint key, byte* outConsumed);

    [LibraryImport(LibraryName)]
    public static partial int prism_treeview_on_context(nint c, delegate* unmanaged[Cdecl]<nint, uint, ushort, ushort, nint, void> fn);
    [LibraryImport(LibraryName)]
    public static partial nint prism_list_new(nint t, byte** itemsPtrs, nuint* itemsLens, nuint itemsN);

    [LibraryImport(LibraryName)]
    public static partial int prism_list_set_selected(nint c, byte hasValue, uint idx, byte confirm);

    [LibraryImport(LibraryName)]
    public static partial int prism_list_bind_selected(nint c, nint sig);

    [LibraryImport(LibraryName)]
    public static partial int prism_list_unbind_selected(nint c);

    [LibraryImport(LibraryName)]
    public static partial int prism_list_on_confirm(nint c, delegate* unmanaged[Cdecl]<nint, uint, nint, void> fn);


    [LibraryImport(LibraryName)]
    public static partial int prism_list_on_context(nint c, delegate* unmanaged[Cdecl]<nint, uint, ushort, ushort, nint, void> fn);
    [LibraryImport(LibraryName)]
    public static partial nint prism_tableview_new(nint t, PrismTableColumnDesc* cols, nuint colsN,
        byte** cellPtrs, nuint* cellLens, nuint cellsN, nuint rowsN,
        PrismCellButtonDesc* buttons, nuint buttonsN);

    [LibraryImport(LibraryName)]
    public static partial int prism_tableview_on_cell_invoke(nint c, delegate* unmanaged[Cdecl]<nint, uint, uint, nint, void> fn);

    [LibraryImport(LibraryName)]
    public static partial int prism_tableview_on_context(nint c, delegate* unmanaged[Cdecl]<nint, uint, ushort, ushort, nint, void> fn);

    [LibraryImport(LibraryName)]
    public static partial int prism_tableview_set_column_style(nint c, uint col, byte fg, byte bg);

    [LibraryImport(LibraryName)]
    public static partial int prism_tableview_set_header_style(nint c, byte fg, byte bg);

    [LibraryImport(LibraryName)]
    public static partial int prism_tableview_set_row_cursor(nint c, uint rowIndex);

    [LibraryImport(LibraryName)]
    public static partial int prism_tableview_click_header(nint c, uint colIndex);

    [LibraryImport(LibraryName)]
    public static partial int prism_tableview_key(nint c, uint key, byte* outConsumed);

    [LibraryImport(LibraryName)]
    public static partial nint prism_breadcrumb_new(nint t, PrismSegmentDesc* segments, nuint segmentsN);

    [LibraryImport(LibraryName)]
    public static partial int prism_breadcrumb_on_invoke(nint c, delegate* unmanaged[Cdecl]<nint, uint, nint, void> fn);

    [LibraryImport(LibraryName)]
    public static partial int prism_breadcrumb_activate(nint c, uint index, ushort* caps, nuint n);

    [LibraryImport(LibraryName)]
    public static partial nint prism_contextmenu_new(nint t, PrismMenuItemDesc* items, nuint itemsN);

    [LibraryImport(LibraryName)]
    public static partial int prism_contextmenu_on_invoke(nint c, delegate* unmanaged[Cdecl]<nint, uint, nint, void> fn);

    [LibraryImport(LibraryName)]
    public static partial int prism_contextmenu_move(nint c, int delta);

    [LibraryImport(LibraryName)]
    public static partial int prism_contextmenu_activate(nint c, ushort* caps, nuint n, byte* outFired);

    [LibraryImport(LibraryName)]
    public static partial int prism_contextmenu_highlight(nint c, uint* outIndex);

    [LibraryImport(LibraryName)]
    public static partial int prism_contextmenu_open(nint c, ushort ax, ushort ay);

    [LibraryImport(LibraryName)]
    public static partial nint prism_contextmenu_open_submenu(nint c, ushort* caps, nuint n);

    [LibraryImport(LibraryName)]
    public static partial int prism_contextmenu_close_submenu(nint c);

    [LibraryImport(LibraryName)]
    public static partial nint prism_themed_new(nint t, nint child, byte theme);

    [LibraryImport(LibraryName)]
    public static partial nint prism_themed_new_colors(nint t, nint child, byte* colors, nuint n);

}

/// <summary>GENERATED (c-abi.md §12) descriptor mirrors for `items_struct`/`items_track` ctor
/// args — one `[StructLayout(Sequential)]` struct per unique `desc_name`, blittable field for
/// field with the header's `Prism<name>` typedef. Top-level (not nested in `NativeMethods`)
/// so a wrapper class's own `Prism.Controls` namespace can reference `Prism.Native.Prism<name>`
/// directly, same as every other native-layer type.</summary>
    [StructLayout(LayoutKind.Sequential)]
    public unsafe struct PrismPropertyRow
    {
        public byte* name_ptr;
        public nuint name_len;
        public byte* value_ptr;
        public nuint value_len;
    }

    [StructLayout(LayoutKind.Sequential)]
    public unsafe struct PrismRichTextRun
    {
        public byte* text_ptr;
        public nuint text_len;
        public byte fg;
        public byte bg;
    }

    [StructLayout(LayoutKind.Sequential)]
    public unsafe struct PrismTabPage
    {
        public byte* title_ptr;
        public nuint title_len;
        public nint content;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct PrismGridTrack
    {
        public byte kind;
        public ushort v;
    }

    [StructLayout(LayoutKind.Sequential)]
    public unsafe struct PrismGridPos
    {
        public ushort row;
        public ushort col;
    }

    [StructLayout(LayoutKind.Sequential)]
    public unsafe struct PrismSectionDesc
    {
        public byte* title_ptr;
        public nuint title_len;
        public nint content;
    }

    [StructLayout(LayoutKind.Sequential)]
    public unsafe struct PrismTreeNodeDesc
    {
        public byte* label_ptr;
        public nuint label_len;
        public byte depth;
        public byte expanded;
    }

    [StructLayout(LayoutKind.Sequential)]
    public unsafe struct PrismTableColumnDesc
    {
        public byte* title_ptr;
        public nuint title_len;
        public ushort width;
    }

    [StructLayout(LayoutKind.Sequential)]
    public unsafe struct PrismCellButtonDesc
    {
        public uint row;
        public uint col;
        public byte* label_ptr;
        public nuint label_len;
        public ushort cap;
        public ushort* invoke_caps_ptr;
        public nuint invoke_caps_len;
    }

    [StructLayout(LayoutKind.Sequential)]
    public unsafe struct PrismSegmentDesc
    {
        public byte* label_ptr;
        public nuint label_len;
        public ushort cap;
    }

    [StructLayout(LayoutKind.Sequential)]
    public unsafe struct PrismMenuItemDesc
    {
        public byte* label_ptr;
        public nuint label_len;
        public ushort cap;
        public byte is_separator;
        public byte depth;
        public byte* id_ptr;
        public nuint id_len;
    }

