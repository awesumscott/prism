/* prism_c.h — the C ABI of the prism UI toolkit (src/cabi/). Design: c-abi.md.
 *
 * GENERATED (c-abi.md §12) from src/cabi/spec.zig by tools/gen-cabi.zig — `zig build cabi-check` fails
 * the build if this file drifts from a fresh run of the generator. Edit spec.zig (or, for the 18
 * FROZEN controls — hand adapters whose real ctor/setter/bind/callback shapes have no accurate
 * mechanical ArgKind/CbKind rendering — the verbatim template in
 * tools/frozen/<name>.{zig,h,cs,ctrl.cs}.txt (the last is the FROZEN control's C# WRAPPER CLASS;
 * `<name>.cs.txt` is only its NativeMethods P/Invoke declarations block), `@embedFile`d by
 * tools/gen-cabi.zig) and regenerate; never hand-edit this file. The Zig implementation
 * is src/cabi/cabi.zig (shared machinery) +
 * src/cabi/generated.zig (per-control, including slice 1 — regenerated symbol-for-symbol); the C#
 * bindings are bindings/csharp/Prism/ (hand-written shared machinery, including each hybrid control's
 * <Name>.Extra.cs — a mechanical entry that ALSO carries a hand export beside it, e.g. Tag/
 * PropertyGrid/CompletionPopup/StatusBar) + bindings/csharp/Prism/Generated/ (NativeMethods.Generated.cs
 * + one wrapper class per control under Generated/Controls/, all mechanically emitted — BUG-F,
 * 01M1T2JKAH; cabi-check diffs that whole directory as its 5th artifact).
 *
 * Naming law (generator-shaped from day one): prism_<control>_new, prism_<control>_set_<field> /
 * _get_<field>, prism_<control>_bind_<field> / _unbind_<field>, prism_<control>_on_<event>. <control> is
 * the control's Zig type name, lowercased, with no separator (TextBlock -> textblock, ScrollBar ->
 * scrollbar) — spec.zig's `name` field IS this string directly.
 *
 * Conventions (c-abi.md §2-§8):
 *   - Every handle is owned by its tree and freed ONLY by prism_tree_destroy. No per-control free.
 *   - Strings are (const uint8_t* ptr, size_t len) UTF-8, NOT NUL-terminated. Inputs are copied by the
 *     library (input and output buffers MAY alias — the library stages the copy). Outputs are BORROWED
 *     and valid only until the next prism call on the same tree that is not a _get (a bound TextBlock's
 *     text lives in its signal's buffer, so any set anywhere on the tree may move it).
 *   - bool crosses as uint8_t (0/1). Enums cross as the stable tags below.
 *   - Every function returns int32_t status (PRISM_OK or a negative PRISM_ERR_*) or a handle that is
 *     NULL on failure (prism_tree_last_error then holds the reason). Nothing panics or unwinds across
 *     the boundary.
 *   - Single-threaded: every call on a tree happens on the thread that created it. No callback is ever
 *     fired from another thread.
 *   - Callbacks receive the control they were registered on and that control's `user` pointer. A
 *     callback may call any prism function on its tree EXCEPT prism_tree_destroy and prism_tree_run
 *     (PRISM_ERR_STATE).
 *   - A control belongs to one tree; passing it to another tree's function is PRISM_ERR_ARG where the
 *     function takes a tree, and undefined where it does not (prism_control_*).
 *   - A SIGNAL belongs to one tree too: every prism_<ctrl>_bind_<field> is PRISM_ERR_ARG when the signal
 *     was created on a DIFFERENT tree than the control (BUG-1, 01M1TAHM6C) — a cross-tree bind would let
 *     either tree's destroy dangle the other's pointer (a freed *Control still in a signal's subscriber
 *     list, or a freed signal a control still points at).
 *   - A control whose FIELD is currently bound to a signal (any prism_<ctrl>_bind_<field>) refuses a
 *     raw prism_<ctrl>_set_<field> with PRISM_ERR_STATE — the bound signal, not the local value, is
 *     what's displayed/read, so a raw write would be silently shadowed rather than taking effect
 *     (cabi review 01M1SQ5S3P, R5). Unbind first, or write through the signal.
 *   - prism_control_set_invoke_caps is PRISM_ERR_KIND on every control kind except Button/Checkbox/Slider/Tag/NumericUpDown/RadioButton/ContextMenu — the
 *     only ones carrying a settable, control-level `invoke_caps` field (the list is generated from the controls that
 *     have one; cabi review 01M1SQ5S3P, NIT; RadioButton added 01M1ST0E4; Tag added 01M1TAHM6C, BUG-3). TableView
 *     also carries `invoke_caps`, but PER CELL (CellButton, one embedded Button per data row) — there is
 *     no single control-level field this export could write, so it stays PRISM_ERR_KIND there and each
 *     cell declares its own set in PrismCellButtonDesc.invoke_caps (c-abi.md §4b).
 *   - An out-of-range index argument (a row/segment/item index beyond the control's current count) is
 *     PRISM_ERR_ARG uniformly (list/propertygrid's set_selected, treeview/tableview's cursor, pagination, stepper and
 *     timepicker setters and constructors — N3, 01M1TAHM6C; c-abi.md §7) —
 *     never a silent clamp or a silent no-op across this boundary, even where the underlying native-Zig
 *     control's own method (e.g. List.setSelected) clamps for a same-process caller.
 *   - An empty (len == 0) OUT string's ptr is NULL — the rule every OUT string in this ABI follows,
 *     uniformly (prism_console_get_line/prism_repl_get_hist, every ABI-minor-5 export, — 01M1T5HZV item
 *     5 — prism_textinput_get_text/prism_textarea_get_text, and — 01M1TT636, ABI minor 6 — the formerly-
 *     exempt prism_textblock_get_text): it matches every IN string's own `ptr == NULL` shortcut for
 *     len == 0 (sliceOf). Conversely a NULL ptr with len > 0 — a string, an array, or a descriptor's string field — is
 *     PRISM_ERR_NULL, never an empty value.
 */
#ifndef PRISM_C_H
#define PRISM_C_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* ── status codes ──────────────────────────────────────────────────────────────────────────────── */
#define PRISM_OK 0
#define PRISM_ERR_NULL -1  /* a required pointer argument was NULL */
#define PRISM_ERR_KIND -2  /* the handle is not the control/signal kind this function expects */
#define PRISM_ERR_OOM -3  /* allocation failed */
#define PRISM_ERR_ARG -4  /* an argument was out of range (bad enum tag, over-cap id, w/h 0, a key Keystroke.fromWire
                                        refuses (reserved bits, control characters, surrogates, unknown key ordinals), y >= h, a child OR a signal from another tree, a child already parented,
                                        re-registering a built-in verb, an item index at/beyond the control's count) */
#define PRISM_ERR_FULL -5  /* a fixed-capacity slot set is full (PRISM_MAX_ACTIONS actions; PRISM_MAX_SUBS binds on one signal) */
#define PRISM_ERR_STATE -6  /* call out of order (row_text before layout, run re-entered, destroy/run from a callback,
                                        set_focus while running, set_<field> while that field is bound — see the conventions above) */
#define PRISM_ERR_UNSUPPORTED -7  /* the run mode is not available on this target / not built yet */
#define PRISM_ERR_DENIED -8  /* invoke: the caps presented do not satisfy the action's cap */
#define PRISM_ERR_NOT_FOUND -9  /* invoke: the control offers no action with that verb */
#define PRISM_ERR_TOO_SMALL -10  /* an output buffer was too small; *out_len holds the needed size */
#define PRISM_ERR_IO -11  /* a backend I/O failure (terminal raw mode, window open) */

/* ── stable tags (match prism's wire numbering: wire_sink.zig verbId = @backingInt(Verb)) ─────── */
enum prism_verb {
    PRISM_VERB_INVOKE = 0,
    PRISM_VERB_TOGGLE = 1,
    PRISM_VERB_SET_VALUE = 2,
    PRISM_VERB_FOCUS = 3,
    PRISM_VERB_SCROLL = 4,
    PRISM_VERB_TEXT = 5,
};
enum prism_role {
    PRISM_ROLE_GROUP = 0,
    PRISM_ROLE_REGION = 1,
    PRISM_ROLE_LABEL = 2,
    PRISM_ROLE_BUTTON = 3,
    PRISM_ROLE_FIELD = 4,
    PRISM_ROLE_TOGGLE = 5,
    PRISM_ROLE_LIST = 6,
    PRISM_ROLE_LISTITEM = 7,
    PRISM_ROLE_MENUITEM = 8,
};
/* core/cell.zig Color = enum(u8) { default, black, red, green, yellow, blue, magenta, cyan, white, sys_accent, sys_danger, sys_hover, sys_border, sys_bevel_light, sys_bevel_dark, sys_bg, sys_fg } */
enum prism_color {
    PRISM_COLOR_DEFAULT = 0,
    PRISM_COLOR_BLACK = 1,
    PRISM_COLOR_RED = 2,
    PRISM_COLOR_GREEN = 3,
    PRISM_COLOR_YELLOW = 4,
    PRISM_COLOR_BLUE = 5,
    PRISM_COLOR_MAGENTA = 6,
    PRISM_COLOR_CYAN = 7,
    PRISM_COLOR_WHITE = 8,
    PRISM_COLOR_SYS_ACCENT = 9,
    PRISM_COLOR_SYS_DANGER = 10,
    PRISM_COLOR_SYS_HOVER = 11,
    PRISM_COLOR_SYS_BORDER = 12,
    PRISM_COLOR_SYS_BEVEL_LIGHT = 13,
    PRISM_COLOR_SYS_BEVEL_DARK = 14,
    PRISM_COLOR_SYS_BG = 15,
    PRISM_COLOR_SYS_FG = 16,
};
enum prism_orientation {
    PRISM_ORIENT_VERTICAL = 0,
    PRISM_ORIENT_HORIZONTAL = 1,
};
enum prism_run_mode {
    PRISM_MODE_TERMINAL = 0,
    PRISM_MODE_WINDOW = 1,
    PRISM_MODE_NATIVE = 2,
    PRISM_MODE_SEMANTIC = 3,
};
/* prism_tree_layout_px's theme selector (c-abi.md §9c) -- the preset whose COLOR identity the host-embed
 * pixel surface is painted in (core/theme.zig's presets, in presetByName order). Dimensional metrics are
 * supplied unconditionally, so PRISM_THEME_DEFAULT is a pixel-native BLACK/GREEN program, not a refusal.
 * PRISM_THEME_SYSTEM (5, ABI 5.3) is the system theme: the colours the host reports through prism_tree_set_system_colors
 * (the built-in classic light set until it does), in the native metrics; it is not one of core/theme.zig's named presets. */
enum prism_theme {
    PRISM_THEME_DEFAULT = 0,
    PRISM_THEME_LIGHT = 1,
    PRISM_THEME_HIGH_CONTRAST = 2,
    PRISM_THEME_CLASSIC = 3,
    PRISM_THEME_NATIVE = 4,
    PRISM_THEME_SYSTEM = 5,
};
/* PrismPixelOptions.font (c-abi.md §9d) -- which BUILT-IN bitmap face the host-embed pixel seam measures
 * and rasterizes with. Closed, and for a harder reason than prism_theme's set: a prism FontMetrics is
 * three function pointers plus a glyph table, so it cannot cross a C boundary as data at all; what a
 * caller names is which of the library's own faces to use. font_scale covers the sizes in between.
 * (The variable-advance glyph-atlas face is deliberately absent -- it is incompatible with the cell
 * adapter this seam builds.) */
enum prism_font {
    PRISM_FONT_8X16 = 0,
    PRISM_FONT_8X8 = 1,
};
#define PRISM_MAX_FONT_SCALE 4u  /* PrismPixelOptions.font_scale's cap (pixel_surface.max_font_scale) */
/* PrismPixelOptions.flags -- which OPTIONAL groups the caller filled in. Explicit bits rather than
 * sentinel values because every field in both groups has a legitimate zero (0x000000 is black; a 0
 * border_radius is the square Win9x corner), so "unset" is not expressible in the value. An unknown bit
 * is PRISM_ERR_ARG, the same rule an unrecognized enum tag gets. */
#define PRISM_PIXEL_OPT_COLORS 0x01u
#define PRISM_PIXEL_OPT_METRICS 0x02u
#define PRISM_PIXEL_COLORS 8u  /* PrismPixelOptions.colors' length: one per enum prism_color_token */
/* prism_tree_layout_px_opts' caller-supplied theme + metrics (c-abi.md §9d). VERSIONED exactly as
 * PrismRunOptions is: zero the struct, set struct_size = sizeof(PrismPixelOptions), and the library
 * rejects a size it does not recognize -- which is what lets the palette, the box model and the font
 * selection each gain a field later without an ABI break. Holds no pointer and no size_t, so this layout
 * (and its sizeof, 72) is the same on 32- and 64-bit targets; prism's own build asserts the number.
 * With flags == 0 it reproduces prism_tree_layout_px(theme) exactly. */
typedef struct prism_pixel_options {
    uint32_t struct_size;      /* sizeof(PrismPixelOptions) -- the version */
    uint32_t flags;            /* PRISM_PIXEL_OPT_* bitset; unknown bits -> PRISM_ERR_ARG */
    uint8_t  theme;            /* enum prism_theme -- the BASE preset the two groups override */
    uint8_t  font;             /* enum prism_font */
    uint8_t  font_scale;       /* integer glyph replication, 1..PRISM_MAX_FONT_SCALE; 0 reads as 1,
                                  above the cap is PRISM_ERR_ARG (never a silent clamp) */
    uint8_t  _pad0;
    uint16_t dpi;              /* 0 => 96 (no scaling); else the BOX metrics below are rescaled per
                                  field for that density. A bitmap face has no continuous size, so
                                  glyph scale is font_scale's job -- a DPI-aware host sets both. */
    uint16_t _pad1;
    /* PRISM_PIXEL_OPT_COLORS: the eight role colors as 0x00RRGGBB, in enum prism_color_token order:
       bg, fg, accent, danger, hover, border, bevel_light, bevel_dark. These REPLACE the preset's
       palette outright: a pixel widget resolves its color by role, so all eight are yours and the
       preset contributes none. One consequence worth knowing: the eight also become the cell color
       VOCABULARY for this surface, so a control given an explicit enum prism_color (a TextBlock fg,
       say) resolves to one of your eight rather than to the dim-ANSI value that name carries
       elsewhere -- prism_color N maps to colors[N-1]. */
    uint32_t colors[PRISM_PIXEL_COLORS];
    /* PRISM_PIXEL_OPT_METRICS: the native-widget box model, in device pixels at the REFERENCE DPI (96)
       -- `dpi` above rescales them, so a caller writes ONE set of numbers whatever the display. */
    uint16_t control_pad;      /* interior padding per side */
    uint16_t control_gap;      /* gap between siblings in a panel */
    uint16_t bevel_width;      /* raised/recessed bevel stroke width (2 = the Win9x 3D look, 1 = flat) */
    uint16_t border_radius;    /* corner radius (0 = square, the classic USER32 look) */
    uint16_t focus_ring_inset;
    uint16_t focus_ring_width;
    uint16_t button_pad_h;     /* extra horizontal padding inside a Button, on top of control_pad */
    uint16_t button_pad_v;
    uint16_t checkbox_box_px;  /* checkbox/radio indicator square side */
    uint16_t scrollbar_thick;  /* scrollbar track width/height */
    uint8_t  bevel_depth;      /* a MODE (0 = solid edge, 1 = gradient), not a length -- never rescaled */
    uint8_t  hover_mix;        /* how far a hovered Button/Checkbox/RadioButton face mixes toward the `hover` role,
                                  over 255; 0 = no hover face. Took the first pad byte at ABI minor 7 (size
                                  unchanged; a zeroed older caller gets 0 = the face it always had, and an older
                                  library ignores the byte, so a caller that needs the face checks the minor). The
                                  presets use 64. */
    uint8_t  _pad2[2];
} PrismPixelOptions;
/* PrismPixelOptions.colors' index order -- core/theme.zig's ColorToken, which PixelTheme.color switches
 * on; prism's build asserts the two stay in step. */
enum prism_color_token {
    PRISM_TOK_BG = 0,
    PRISM_TOK_FG = 1,
    PRISM_TOK_ACCENT = 2,
    PRISM_TOK_DANGER = 3,
    PRISM_TOK_HOVER = 4,
    PRISM_TOK_BORDER = 5,
    PRISM_TOK_BEVEL_LIGHT = 6,
    PRISM_TOK_BEVEL_DARK = 7,
};
/* Semantic state flags (core/control.zig TreeState). These are NOT the semantic wire's state-byte bit
 * positions: that byte (wire_sink.zig stateByte) is bit 0 focused, 1 disabled, 2 checked, 3 selected,
 * 4 hovered, 5 expanded-is-known, 6 expanded's value (wire v3). */
#define PRISM_STATE_DISABLED 0x01u
#define PRISM_STATE_CHECKED 0x02u
#define PRISM_STATE_SELECTED 0x04u
#define PRISM_STATE_HOVERED 0x08u
/* A keystroke: `key` in prism_tree_key and prism_{repl,treeview,tableview}_key. One uint32_t, either
 *   TEXT  -- bit 31 clear: one Unicode scalar value, inserted or matched as a character. Never a command,
 *            whatever its value (Private Use included). A C0/C1 control (U+0000..001F, U+007F..009F), a
 *            surrogate or a value above U+10FFFF is PRISM_ERR_ARG. Space is text: 0x20.
 *   CHORD -- PRISM_CHORD(keycode, mods): a named key (Enter, Tab, an arrow, F5 ...) or a character key held
 *            with Ctrl/Alt/Meta. `keycode` is an enum prism_key value (PRISM_KEYCODE_*), `mods` a PRISM_MOD_*
 *            set (0 for none). PRISM_KEYCODE_NUMPAD_ENTER is accepted and means Enter. An unknown keycode,
 *            a modifier or lock key (PRISM_KEYCODE_SHIFT_LEFT .. PRISM_KEYCODE_CAPS_LOCK), or any of bits
 *            12..30 set is PRISM_ERR_ARG.
 * Shift-Tab is PRISM_CHORD(PRISM_KEYCODE_TAB, PRISM_MOD_SHIFT). The context request is
 * PRISM_CHORD(PRISM_KEYCODE_CONTEXT_MENU, 0) or PRISM_CHORD(PRISM_KEYCODE_F10, PRISM_MOD_SHIFT). */
#define PRISM_KEYSTROKE_CHORD 0x80000000u
#define PRISM_CHORD(keycode, mods) (PRISM_KEYSTROKE_CHORD | ((uint32_t)(mods) << 8) | (uint32_t)(keycode))

#define PRISM_CAP_PUBLIC 0u  /* core.PUBLIC — no cap required */
#define PRISM_MAX_ACTIONS 4u  /* per-control action slots (c-abi.md §4), built-ins included */
#define PRISM_MAX_SUBS 16u  /* binds per signal (reactivity/subscriber_list.zig MAX_SUBS) */
#define PRISM_ID_MAX 16u  /* automation id bytes (core.ID_MAX) */
#define PRISM_SEMANTIC_MAX_EVENTS 64u  /* wire_sink.zig MAX_EVENTS; beyond it the stream is flagged truncated */
/* Byte 0 of a serialized semantic stream is a flags byte (wire_sink.zig FLAG_*). */
#define PRISM_SEM_FLAG_TRUNCATED 0x01u  /* the stream lacks something the tree had: events past MAX_EVENTS were dropped, OR a name/value/label was cut (arena full, or over 255 bytes) */
#define PRISM_SEM_FLAG_BAD_ID 0x02u  /* an action-bearing node had no/over-long id; its verbs were withheld */

/* ── opaque handles ─────────────────────────────────────────────────────────────────────────────── */
typedef struct PrismTree PrismTree;        /* owns every node/signal below; the arena + the headless Surface */
typedef struct PrismControl PrismControl;  /* a C-layer Node record (kind + user + actions + the control body) */
typedef struct PrismSignal PrismSignal;    /* a tree-owned Signal of one of the four kinds */
typedef struct PrismStrSink PrismStrSink;  /* ABI major 2, c-abi.md §4a: a variable-count string result's
                                               tree-owned, reused sink; writable only inside the one
                                               callback that received it -- see prism_strsink_push */

/* ── callbacks ─────────────────────────────────────────────────────────────────────────────────── */
typedef void (*prism_action_fn)(PrismControl* control, void* user);
typedef void (*prism_bool_fn)(PrismControl* control, uint8_t value, void* user);
/* ABI minor 1 (c-abi.md §12): the on_change shape for a usize-valued control (Stepper, …) — usize's
 * wire width is uint32_t ("u32 carries prism's usize indices"), matching prism_signal_u32_*. */
typedef void (*prism_u32_fn)(PrismControl* control, uint32_t value, void* user);
/* ABI minor 1: the on_change shape for an f32-valued control (Slider, ScrollBar, …). */
typedef void (*prism_f32_fn)(PrismControl* control, float value, void* user);
/* ABI minor 2 (01M1ST0DE): the on_change shape for a two-uint8_t-valued control (TimePicker's hour +
 * minute — doesn't fit any single-value callback shape above). */
typedef void (*prism_u8u8_fn)(PrismControl* control, uint8_t a, uint8_t b, void* user);
/* ABI minor 2: the on_change shape for an enum-valued control (ColorPicker's enum prism_color). */
typedef void (*prism_u8enum_fn)(PrismControl* control, uint8_t value, void* user);
/* ABI minor 3 (01M1ST0DP): the on_change/on_submit shape for a str-VALUED hook (TextInput's on_change/
 * on_submit, Console's on_submit) — the same never-NUL-terminated (ptr, len) UTF-8 convention every
 * string crosses the boundary with (item 2 above). ptr is NULL when len == 0. */
typedef void (*prism_str_fn)(PrismControl* control, const uint8_t* ptr, size_t len, void* user);
typedef void (*prism_tick_fn)(void* user);
/* ABI minor 5 (01M1SZMYSK): the per-ITEM invoke shape for a control whose interactive unit is a single
 * item rather than the whole control (a Breadcrumb segment, a ContextMenu entry) -- one callback
 * registered per CONTROL; the index tells the caller which item fired. */
typedef void (*prism_index_fn)(PrismControl* control, uint32_t index, void* user);
/* ABI minor 5: the per-item shape for a hook that ALSO carries a str payload keyed by an index
 * (PropertyGrid's on_commit(row, new_value)). */
typedef void (*prism_index_str_fn)(PrismControl* control, uint32_t index, const uint8_t* ptr, size_t len, void* user);
/* ABI major 4 (01M28J533): the per-CELL invoke shape -- the interactive unit is a (row, column) PAIR in a
 * grid, not one position in a sequence, so prism_index_fn's single uint32_t cannot name it (packing two
 * coordinates into one word would define a convention every binding must then un-pack). TableView's
 * control-column cell buttons are its consumer: ONE callback registered per CONTROL (prism_tableview_
 * on_cell_invoke), `row` the DATA row the caller supplied at construction -- invariant under the table's
 * own sort -- and `col` the column index. `control` is the TABLEVIEW's handle: the embedded cell Button
 * is internal to the control and has no handle in this ABI. */
typedef void (*prism_cell_fn)(PrismControl* control, uint32_t row, uint32_t col, void* user);
/* ABI minor 7 (01M8XMBKFP): TableView's context request -- a secondary press (right-click) or the Menu key on
 * the table. `row` is the DATA row asked about (invariant under the table's sort, as prism_cell_fn's), or
 * PRISM_ROW_NONE for the header, the blank area below the rows, or an empty table; `x`, `y` are a point in the
 * root's layout space (cells, surface pixels, or window client pixels natively) that prism_contextmenu_open
 * takes as it is. The callback opens its menu by pushing one; the table has already moved its row cursor to the
 * row. `control` is the TABLEVIEW's handle. */
typedef void (*prism_row_context_fn)(PrismControl* control, uint32_t row, uint16_t x, uint16_t y, void* user);
#define PRISM_ROW_NONE 0xFFFFFFFFu  /* prism_row_context_fn's `row` when no row was asked about */
/* ABI 5.3 (A1): a style as three bytes, 0 meaning unset in each (fg/bg a prism_color, elevation a prism_elevation). The row-style
 * callback's out parameter; it arrives zeroed. */
enum prism_elevation { PRISM_ELEVATION_DEFAULT = 0, PRISM_ELEVATION_FLAT = 1, PRISM_ELEVATION_RAISED = 2, PRISM_ELEVATION_RECESSED = 3 };
typedef struct PrismStyle { uint8_t fg; uint8_t bg; uint8_t elevation; uint8_t _pad; } PrismStyle;
/* prism_control_on_row_style's hook, for a List, TableView or TreeView: `row` is the List's row index, the TableView's DATA row
 * (right under a sort) or the TreeView's VISIBLE row. Fill *out (a byte that is not a colour or elevation reads as unset); it is
 * laid over the control's own style. Called while the control draws: be quick. A call back into the tree that frees or replaces what is being drawn (prism_tree_layout*, _frame*, _set_focus, _destroy) or rewrites what the draw reads (prism_tree_set_system_colors) returns PRISM_ERR_STATE (ABI 5.3). */
typedef void (*prism_row_style_fn)(PrismControl* control, uint32_t row, PrismStyle* out, void* user);
/* The writer a prism_copy_fn fills; valid only inside that call. */
typedef struct PrismCopyOut PrismCopyOut;
typedef void (*prism_copy_fn)(PrismControl* control, PrismCopyOut* out, void* user);
/* After a copy that offered text: 0 ok (a native clipboard confirmed), 1 sent (OSC 52, the browser: nothing can confirm), 2 unsupported, 3 failed. */
typedef void (*prism_copied_fn)(PrismControl* control, uint8_t result, void* user);
/* ABI minor 5: Repl's on_eval -- the ONE callback in this ABI that RETURNS data. `in`/`in_len` carry the
 * submitted command; the callback writes its result (if any) into the caller-provided `out`/`out_cap`
 * (a tree-owned scratch buffer, PRISM_EVAL_OUT_CAP bytes) and sets `*out_len` to the bytes written
 * (clamped to out_cap by the trampoline, mirroring prism_tree_row_text's "needed vs fit" split),
 * returning 1 if it produced output or 0 for none. */
typedef uint8_t (*prism_eval_fn)(PrismControl* control, const uint8_t* in, size_t in_len,
                                 uint8_t* out, size_t out_cap, size_t* out_len, void* user);
/* ABI major 2 (c-abi.md §4a): a callback returning a VARIABLE NUMBER of strings (Repl's on_candidates --
 * the first, and so far only, consumer). prism_eval_fn's out-buffer caps both the count and the bytes and
 * cannot be retried for a bigger buffer without re-running the caller's code, so this shape hands the
 * callback the opaque, tree-owned PrismStrSink (below) it pushes each string into (prism_strsink_push)
 * and returns 1 to commit what it pushed or 0 for "no result". */
typedef uint8_t (*prism_strlist_fn)(PrismControl* control, const uint8_t* in, size_t in_len,
                                    PrismStrSink* out, void* user);
/* Push one string into `s`, copied in at the push (never a borrowed pointer past this call -- the strings
 * conventions above). PRISM_ERR_STATE outside the one callback `s` was opened for. A failed push
 * (PRISM_ERR_NULL for ptr == NULL with len > 0; PRISM_ERR_OOM) marks the WHOLE list for discard -- a
 * consumer never shows a silently partial list (c-abi.md §4a "all or nothing"). */
int32_t prism_strsink_push(PrismStrSink* s, const uint8_t* ptr, size_t len);

/* ── library ───────────────────────────────────────────────────────────────────────────────────── */
/* (major << 16) | minor. Major bumps on an incompatible change to this header; minor on an additive one.
 * The C# side refuses a different major and probes optional symbols for a newer minor. */
uint32_t prism_abi_version(void);
#define PRISM_ABI_MAJOR 5u  /* 01M970B84: `key` in prism_tree_key and the three per-control _key exports is a
                                keystroke in wire form (c-abi.md §9j); the C0 and U+F0xx command codes are gone.
                                The break is semantic: the signatures stand, and an old caller's 0x0D is now
                                PRISM_ERR_ARG and its 0xF002 is text. Minor resets to 0.
                                Also semantic, and also major 5 (01M970B8B; each answered something milder before):
                                prism_treeview_set_cursor, prism_tableview_set_row_cursor and prism_tableview_click_header
                                with an out-of-range index are PRISM_ERR_ARG; prism_control_set_state with a bit beyond
                                DISABLED|CHECKED|SELECTED|HOVERED is PRISM_ERR_ARG (HOVERED is known, not settable, and the
                                control keeps its hover); PrismPixelOptions.bevel_depth above 1 is PRISM_ERR_ARG; a NULL
                                pointer with a count is PRISM_ERR_NULL everywhere, never an empty value.
                                Also removed in major 5: prism_textinput_set_multiline (TextInput is single-line; use a TextArea).
                                prism_textarea_on_change takes prism_str_fn; prism_textarea_set_text is limited by PRISM_TEXTAREA_CAP bytes
                                (no line limits); prism_textarea_get_text borrows until the next mutation;
                                prism_textarea_append_line added.
                                (previous: major 4, 01M28J533: prism_tableview_new gains a `buttons` parameter -- the control
                                column cell buttons (PrismCellButtonDesc[], c-abi.md §4b). A cell button
                                is CONSTRUCTION data (prism.Column.buttons is consumed by TableView.init's
                                own row build), so no additive setter could carry it, and the ctor's ARITY
                                changes: an old caller's call site does not compile, let alone link, against
                                this header. Minor resets to 0.
                                Prior bump (major 3): ContextMenu's PrismMenuItemDesc gained `id_ptr`/`id_len` (the
                                row's author-assigned automation id, c-abi.md §9b) so a menu row's verb can
                                reach the semantic wire at all (the id authoring gate, FLAG_BAD_ID). UNLIKE
                                the prior `depth` bump, this does NOT fit in the struct's tail padding: two
                                more (ptr, len) fields GROW sizeof(PrismMenuItemDesc) (24 -> 40 on x86_64,
                                12 -> 20 on i686), so an old caller's array stride is flat-out wrong against
                                the new library. Minor resets to 0.
                                Prior bump (major 2): ContextMenu's PrismMenuItemDesc gained `depth` -- in
                                the struct's former tail padding, so no size or offset moved; the break was
                                SEMANTIC (an old caller never wrote that byte, so whatever it held read as a
                                depth) -- and TreeView's depth parse tightened to the strict §3a rule (a
                                behavior change a caller could observe): one bump, both changes (01M28J4MT,
                                01M28K41M). */
#define PRISM_ABI_MINOR 3u  /* major 5: (3, 01M9VDHAT) prism_list_on_context(c, fn) -- List's context request, the twin of
                                prism_tableview_on_context with the same prism_row_context_fn (`row` the row index or PRISM_ROW_NONE); a
                                menu opened from its callback follows the request's source like the table's and tree's. One new symbol,
                                nothing existing touched; an ABI-5.2 caller links and runs unchanged. Also at 3 (A1, 01M9V871N), all additive:
                                the style override on every kind (prism_control_set_fg / _set_bg / _set_elevation, enum prism_elevation) with its
                                part targets (prism_tableview_set_column_style / _set_header_style, prism_tabcontrol_set_selected_tab_style,
                                prism_control_on_row_style with prism_row_style_fn), prism_themed_new / _new_colors (a theme scope), prism_control_set_mnemonics
                                (and the `&` label rule, c-abi.md §9k), and the list copy surface (prism_control_set_copy / _on_copy / prism_copy_put /
                                _on_copied, c-abi.md §9k); the colour enum gained the eight sys_* roles 9..16 (Y1; sys_bg / sys_fg: the host's background / foreground); prism_tree_run's null theme is the system theme (terminal: the terminal's own colours; window: the host's colours, native look; native: the OS's), no longer black/green; prism_tree_set_system_colors and PRISM_THEME_SYSTEM = 5, the host's own colours for the pixel seam (Y2, c-abi.md §9l). The four per-kind set_fg exports stay and
                                write the same field. (2, 01M9VBGEE) a BEHAVIOR change, no new symbol -- arrows never move focus between controls (Tab and
                                Shift+Tab only): prism_tree_key answers *out_consumed = 0 for an arrow no control took (a text caret
                                edge and a radio group's move are still 1), and a radio group is one Tab stop. A caller that read
                                consumed = 1 as "the arrow was used" must now read 0 as "the host may use it". Also at 2: prism_contextmenu_open no longer
                                highlights row 0 -- a pointer open starts on none, so prism_contextmenu_activate right after it fires nothing and
                                prism_contextmenu_open_submenu answers PRISM_ERR_STATE until a row is highlighted (prism_contextmenu_move); an
                                open from inside a keyboard (Menu key / Shift+F10) prism_tableview_on_context / prism_treeview_on_context callback
                                still opens on the first item. prism_toolbar_new's children are one Tab stop, Left/Right moving among them. An ABI-5.1 caller links
                                and runs unchanged. (1, 01M972P74) prism_tree_preedit, prism_tree_text_anchor, prism_tree_take_composition_cancel
                                (the pixel seam's IME composition, c-abi.md §9j); additive, an ABI-5.0 caller links and runs
                                unchanged. (0, 01M970B84) the keystroke wire form (above). Previous, major 4: (11, 01M93SW0QV) the clipboard call that says what its OK was --
                                prism_clipboard_set_text_ex(text, len, out_sent): out_sent 1 = the host sent a request
                                nothing can confirm (a terminal's OSC 52, the browser), 0 = a native clipboard confirmed
                                it (c-abi.md §9g). One new symbol, nothing existing touched; prism_clipboard_set_text
                                answers PRISM_OK for both as before, so an ABI-4.10 caller links and runs unchanged.
                                Also at 11 (01M93RDVZ): prism_treeview_on_context(c, fn) -- the TreeView twin of
                                prism_tableview_on_context, the same prism_row_context_fn with `row` the VISIBLE row or
                                PRISM_ROW_NONE (c-abi.md §9h). A second new symbol, nothing existing touched.
                                (10) a BEHAVIOR change, no new symbol -- prism_tree_run with PRISM_MODE_WINDOW
                                opens the desktop window (c-abi.md §9i) in a library built with the desktop host
                                (-Ddesktop=wgz; Windows and Linux/X11); every other build answers PRISM_ERR_UNSUPPORTED for it,
                                as before. A caller that treated the answer as "this library has no window" can read
                                the capability off it. An ABI-4.9 caller links and runs unchanged.
                                (9) a BEHAVIOR change, no new symbol -- prism_tree_key routes an arrow
                                through FocusRing.handleArrow: offered to the focused control's on_keystroke (its answer
                                is the claim), kept by a text control (Left/Right; Up/Down when multi-line), else it
                                moves focus; consumed = 1 for each of those. It answered 0 for an arrow no control
                                took and never moved focus. prism_tree_run no longer offers a declined arrow to the
                                control twice, and PrismRunOptions.raw_arrows = 1 now means exactly "an arrow never
                                moves focus" (a declined arrow no longer does). A caller that read consumed = 0 as
                                "an arrow nobody wanted" sees 1. An ABI-4.8 caller links and runs unchanged.
                                (8) prism_tree_set_context_synthesis(t, on) -- whether the
                                pixel seam's router makes the context request from the secondary button (c-abi.md
                                §9h), so a host that sends PRISM_POINTER_KIND_CONTEXT and the secondary button's
                                edges makes one request per gesture. One new symbol, nothing existing touched, so an
                                ABI-4.7 caller links and runs unchanged.
                                (7, 01M8XMBKFP) the context request -- prism_tableview_on_context(c, fn)
                                with prism_row_context_fn and PRISM_ROW_NONE (c-abi.md §9h). One new symbol; and two
                                existing inputs became valid with no symbol of their own: prism_tree_pointer_event
                                kind PRISM_POINTER_KIND_CONTEXT (5) and prism_tree_key's Menu-key chord (the Menu key and
                                Shift+F10; enum prism_key's PRISM_KEYCODE_CONTEXT_MENU is the key-edge form). Also new at this minor
                                with no symbol: PrismPixelOptions.hover_mix (01M8QEP4J), the first former _pad2
                                byte, read with PRISM_PIXEL_OPT_METRICS. An ABI-4.6 caller links and runs unchanged.
                                (6, 01M8X8EN5) the OS clipboard -- prism_clipboard_set_text(text, len),
                                process-wide, valid while a loop runs (c-abi.md §9g). One new symbol, nothing existing
                                touched, so an ABI-4.5 caller links and runs unchanged.
                                (5, 01M8SDEFG) word wrap -- prism_textblock_set_wrap and
                                prism_richtext_set_wrap (uint8_t flag, 0 = one clipped row), through the
                                controls' setWrap so measure invalidates. Two new symbols, nothing existing
                                touched, so an ABI-4.4 caller links and runs unchanged.
                                (4, 01M8QSBE5) the pointer stream over the pixel seam
                                (c-abi.md §9d) -- prism_tree_pointer_event carries kind, button, a held-buttons
                                mask and mods (the missed-up recovery a browser page has), prism_tree_pointer_wheel
                                a wheel with its unit, prism_tree_release_input the release a host owes before
                                it rebuilds controls; enum prism_pointer_kind / prism_pointer_button /
                                prism_wheel_unit and the PRISM_BUTTONS_* / PRISM_POINTER_* bits are generated.
                                Three new symbols, nothing existing touched, so an ABI-4.3 caller links and runs
                                unchanged.
                                (3, 01M8QEP4D) the pixel seam's keyboard and Image pixels
                                (c-abi.md §9e) -- prism_tree_key_edge crosses a PHYSICAL key edge (down /
                                repeat / up, enum prism_key) and prism_tree_host_focus a focus change that
                                releases held keys; prism_image_set_pixels / _clear_pixels borrow a host
                                buffer for an Image. Four new symbols and three generated enums/defines,
                                nothing existing touched, so an ABI-4.2 caller links and runs unchanged.
                                (2, 01M2M8MQ7) the pixel seam's remaining two knobs
                                (c-abi.md §9d) -- prism_tree_pointer_move routes the host's pointer MOVES
                                (hover: the half of the device that is not a click), and
                                prism_tree_layout_px_opts takes a VERSIONED PrismPixelOptions so a host
                                can supply its own palette, box metrics, DPI and font selection instead of
                                only a preset tag. Two new symbols and one new struct; prism_tree_layout_px
                                is retained and forwards to the options form, so an ABI-4.1 caller links
                                and runs unchanged.
                                (1, 01M1TT63N) the HOST-EMBED pixel seam -- four new
                                symbols (prism_tree_layout_px / _frame_px / _pixels / _pointer, c-abi.md
                                §9c) letting a host render prism content into a window IT owns and route
                                its OWN pointer device. Purely additive: no existing signature, struct or
                                constant moved, so an ABI-4.0 caller links and runs unchanged -- which is
                                the case this major/minor split exists to express (§10a).
                                (0) TableView control-column cell buttons (above).
                                Prior major (3): (0) ContextMenu row ids. Prior major (2): (0) the
                                §3a depth rule, the ContextMenu cascade, the §4a PrismStrSink + Repl
                                completion seams; (1) the semantic stream's per-event typed value
                                (01M28M28Q); (2) the semantic stream carries its own format version (byte 1,
                                PRISM_SEM_WIRE_VERSION -- a reader rejects a version it does not know), a
                                ContextMenu owns the keyboard while it is the topmost overlay entry
                                (prism_control_set_invoke_caps grants its keyboard caps), and a focused Repl
                                gets Tab before the focus ring (01M28T85G); (3) prism_tree_semantic projects
                                the overlay entries floating above `root` (stream version 2's `layer`
                                record), and prism_tree_key's key owner is the topmost entry WITH an on_keystroke
                                -- a key-transparent entry above it no longer returns the keys to the focus
                                ring (01M28TCAF). A library/header mismatch here fails the prism test build
                                (cabi_test.zig). */
#define PRISM_SEM_WIRE_VERSION 3u  /* prism_tree_semantic's in-band stream format version: byte 1 of every
                                        stream is (0x80 | PRISM_SEM_WIRE_VERSION); see c-abi.md §10 */
#define PRISM_EVAL_OUT_CAP 4096u  /* prism_eval_fn's out/out_cap scratch buffer size (Repl.on_eval/on_complete) */
#define PRISM_MAX_GRID_TRACKS 16u  /* Grid's cols/rows cap (prism.MAX_GRID_TRACKS) -- prism_grid_new rejects more */
#define PRISM_MAX_OVERLAYS 8u  /* the OverlayLayer's fixed stack depth cap (prism.MAX_OVERLAYS) -- prism_tree_overlay_push rejects more */
#define PRISM_MAX_SUB_ITEMS 64u  /* a ContextMenu branch's direct-children cap (prism.CTX_MAX_SUB_ITEMS) -- prism_contextmenu_new rejects more */

/* ── tree lifecycle ─────────────────────────────────────────────────────────────────────────────── */
PrismTree* prism_tree_new(void);
/* Frees every control, signal, and buffer the tree owns. PRISM_ERR_STATE (and nothing freed) while
 * prism_tree_run is on the stack or a callback is in flight. */
int32_t    prism_tree_destroy(PrismTree* tree);
/* The status behind the most recent NULL-returning constructor on this tree (PRISM_ERR_OOM / _ARG /
 * _NULL / _KIND); PRISM_OK if none. Cleared by the next successful constructor. */
int32_t    prism_tree_last_error(PrismTree* tree);

/* ── generic control surface (any kind) ────────────────────────────────────────────────────────── */
int32_t prism_control_set_user(PrismControl* c, void* user);
int32_t prism_control_get_user(PrismControl* c, void** out_user);
/* Semantic face: role, name (mutable; growable per-control buffer), automation id (<= PRISM_ID_MAX,
 * REQUIRED on any action-bearing node the semantic wire is to advertise — else PRISM_SEM_FLAG_BAD_ID and
 * its verbs are withheld), state bits, observe cap + tombstone. */
int32_t prism_control_set_role(PrismControl* c, uint8_t role);
int32_t prism_control_set_name(PrismControl* c, const uint8_t* ptr, size_t len);
int32_t prism_control_set_id(PrismControl* c, const uint8_t* ptr, size_t len);
/* Style override (ABI 5.3), valid on every kind: ink, surface and frame affordance; 0 unsets, a byte that is not a prism_color /
 * prism_elevation is PRISM_ERR_ARG. It applies to this control and the parts it builds, never to the content it holds (c-abi.md §9k).
 * prism_control_set_mnemonics: whether the label is &-marked text (`&&` is a literal &); a labelled kind starts on (§9k). */
int32_t prism_control_set_fg(PrismControl* c, uint8_t color);
int32_t prism_control_set_bg(PrismControl* c, uint8_t color);
int32_t prism_control_set_elevation(PrismControl* c, uint8_t elevation);
int32_t prism_control_set_mnemonics(PrismControl* c, uint8_t on);
/* Row style and copy, for a List, TableView or TreeView (PRISM_ERR_KIND on any other kind; c-abi.md §9k). NULL clears a hook. */
int32_t prism_control_on_row_style(PrismControl* c, prism_row_style_fn fn);
int32_t prism_control_set_copy(PrismControl* c, uint8_t mode);   /* 0 the built-in selection text, 1 off (the key goes on); replaces an on_copy writer */
int32_t prism_control_on_copy(PrismControl* c, prism_copy_fn fn);   /* the app writes the text with prism_copy_put; NULL restores the built-in text */
int32_t prism_copy_put(PrismCopyOut* out, const uint8_t* ptr, size_t len);   /* append UTF-8; only inside a prism_copy_fn (else PRISM_ERR_STATE) */
int32_t prism_control_on_copied(PrismControl* c, prism_copied_fn fn);
/* TabControl: the selected tab's fg inks its label (0 = the accent), bg fills it. */
int32_t prism_tabcontrol_set_selected_tab_style(PrismControl* c, uint8_t fg, uint8_t bg);
int32_t prism_control_set_state(PrismControl* c, uint8_t state_bits);   /* DISABLED|CHECKED|SELECTED, repaints; HOVERED is the pointer router's: ignored here; other bits ARG */
int32_t prism_control_set_observe_cap(PrismControl* c, uint16_t cap, uint8_t tombstone);
/* Register an action: verb tag + gating cap + the C callback (receives control + user). `fn` MAY be NULL:
 * a cap-gated, discoverable action with no handler (the app_tree "Delete" shape). Up to PRISM_MAX_ACTIONS
 * per control INCLUDING the control's built-ins (a Checkbox is born with .toggle); PRISM_ERR_FULL beyond.
 * Re-registering a verb the caller added replaces it; re-registering a BUILT-IN verb is PRISM_ERR_ARG, except a Slider's or NumericUpDown's set_value with a NULL fn, which sets the cap that gates its keys. */
int32_t prism_control_add_action(PrismControl* c, uint8_t verb, uint16_t cap, prism_action_fn fn);
/* The cap-set the control itself presents when the USER activates it (Enter/Space/click) — Button/
 * Checkbox/RadioButton `invoke_caps`. Empty by default, so a cap-gated action can only fire from the
 * keyboard if the control presents that cap. Copied. PRISM_ERR_KIND on any other control kind. */
int32_t prism_control_set_invoke_caps(PrismControl* c, const uint16_t* caps, size_t n);
/* Tag's SECOND constructor variant (class D, 01M1ST0E4) — a closable tag chip whose × close affordance
 * invokes `fn` (cap-checked against `cap`) on Enter/Space (keyboard) AND on prism_control_invoke(tag,
 * PRISM_VERB_INVOKE, ...) (agent path) — both routed through the SAME registration. A hand export beside
 * the mechanical `prism_tag_new` (below, in the per-control section); needs no new Kind. */
PrismControl* prism_tag_new_closable(PrismTree* t, const uint8_t* ptr, size_t len, uint16_t cap, prism_action_fn fn);
/* Drive a verb the way an agent would: cap-checked through invokeAction (PRISM_ERR_DENIED /
 * PRISM_ERR_NOT_FOUND). `caps` is the presented cap-set, borrowed for the call only (NULL, 0 = PUBLIC). */
int32_t prism_control_invoke(PrismControl* c, uint8_t verb, const uint16_t* caps, size_t n);
/* Arranged rect after the last layout, in the ACTIVE PROJECTION'S layout unit: cells under the headless
 * cell seam and a terminal run, client PIXELS under a native (prism_tree_run PRISM_MODE_NATIVE) run AND
 * under the host-embed pixel seam (prism_tree_layout_px, c-abi.md §9c -- which is what lets a host pass
 * its own mouse coordinate straight to prism_tree_pointer). The same
 * holds for prism_tree_overlay_push's rect and for prism_contextmenu_open's (ax, ay) — one tree, many
 * projections, so a placement export speaks whichever unit the running projection lays out in
 * (c-abi.md §9b). A tree has ONE arranged geometry: calling both layout entry points re-arranges it
 * in the later one's unit, so a host picks a seam and stays in it. */
int32_t prism_control_rect(PrismControl* c, uint16_t* x, uint16_t* y, uint16_t* w, uint16_t* h);

/* ── smaller class-C omissions (01M1SZMYSK) — hand exports beside an already-mechanical spec.zig entry
 * (completionpopup/statusbar/propertygrid), exactly like prism_tag_new_closable above; none need a new
 * Kind. */
/* CompletionPopup's on_accept — its real signature is ctx-only (no PrismControl*), unlike prism_str_fn's
 * own shape; wired via a dedicated trampoline instead of widening prism_str_fn. PRISM_ERR_STATE on a
 * Repl-owned popup (prism_repl_popup's handle) -- the popup-completion seam owns that hook itself
 * (c-abi.md §9b). */
int32_t       prism_completionpopup_on_accept(PrismControl* c, prism_str_fn fn);
/* StatusBar's SECOND ctor variant — initWidths(panes, widths) — a distinct ctor_fn the table's
 * one-ctor-per-spec shape can't express alongside the plain init(panes) already tabled. `widths` are in
 * ABSTRACT LAYOUT UNITS (scaled by the layout context's unit width like Grid.Track.fixed: columns in a terminal,
 * average-character widths in a native window -- not pixels); PRISM_PANE_FIT (0xFFFF) sizes that pane to its
 * current text instead. The last pane always fills the remainder. `widths` may be shorter than `panes`
 * (equal-share for the unspecified tail) or empty (equal-share throughout). */
#define PRISM_PANE_FIT 0xFFFFu
PrismControl* prism_statusbar_new_widths(PrismTree* t, const uint8_t* const* panes_ptrs, const size_t* panes_lens,
                                          size_t panes_n, const uint16_t* widths, size_t widths_n);
/* PropertyGrid's `selected` is a plain ?usize FIELD (no setSelected method) — set directly; has_value = 0
 * clears the selection. on_commit(row, new_value) needed the new prism_index_str_fn. */
int32_t       prism_propertygrid_set_selected(PrismControl* c, uint8_t has_value, uint32_t idx);
int32_t       prism_propertygrid_on_commit(PrismControl* c, prism_index_str_fn fn);

/* ── descriptor mirrors (items_struct / items_track, ABI minor 3) ───────────────────────────────── */
typedef struct PrismPropertyRow {
    const uint8_t* name_ptr;
    size_t name_len;
    const uint8_t* value_ptr;
    size_t value_len;
} PrismPropertyRow;

typedef struct PrismRichTextRun {
    const uint8_t* text_ptr;
    size_t text_len;
    uint8_t fg;
    uint8_t bg;
} PrismRichTextRun;

typedef struct PrismTabPage {
    const uint8_t* title_ptr;
    size_t title_len;
    PrismControl* content;
} PrismTabPage;

/* Grid's own track-descriptor mirror (ArgKind.items_track, spec.zig): kind 0=fixed 1=auto 2=star. */
typedef struct PrismGridTrack {
    uint8_t kind;
    uint16_t v;
} PrismGridTrack;

typedef struct PrismGridPos {
    uint16_t row;
    uint16_t col;
} PrismGridPos;

typedef struct PrismSectionDesc {
    const uint8_t* title_ptr;
    size_t title_len;
    PrismControl* content; /* parented; must not already belong to another parent/tree */
} PrismSectionDesc;

typedef struct PrismTreeNodeDesc {
    const uint8_t* label_ptr;
    size_t label_len;
    uint8_t depth; /* §3a: rows[0].depth == 0, each row at most one deeper than its predecessor, else prism_treeview_new is PRISM_ERR_ARG (01M28K41M) */
    uint8_t expanded; /* seed the initial expansion state */
} PrismTreeNodeDesc;

typedef struct PrismTableColumnDesc {
    const uint8_t* title_ptr;
    size_t title_len;
    uint16_t width;
} PrismTableColumnDesc;

typedef struct PrismCellButtonDesc {
    uint32_t row; /* the DATA row this cell button belongs to; a column's rows must be 0..k-1, each exactly once, else prism_tableview_new is PRISM_ERR_ARG (never a silently dropped cell) */
    uint32_t col; /* the column index; < cols_n, else PRISM_ERR_ARG */
    const uint8_t* label_ptr;
    size_t label_len;
    uint16_t cap; /* the cap gating THIS cell's .invoke action (0 = PUBLIC) */
    const uint16_t* invoke_caps_ptr;
    size_t invoke_caps_len; /* caps this cell PRESENTS on keyboard (Enter) activation, per cell -- mirrors Button.invoke_caps; a pointer click presents the viewer's own caps instead */
} PrismCellButtonDesc;

typedef struct PrismSegmentDesc {
    const uint8_t* label_ptr;
    size_t label_len;
    uint16_t cap;
} PrismSegmentDesc;

typedef struct PrismMenuItemDesc {
    const uint8_t* label_ptr;
    size_t label_len;
    uint16_t cap;
    uint8_t is_separator;
    uint8_t depth; /* §3a: rows[0].depth == 0, each row at most one deeper than its predecessor, else prism_contextmenu_new is PRISM_ERR_ARG; a separator can't be a branch */
    const uint8_t* id_ptr;
    size_t id_len; /* 01M296ERP: the row's author-assigned automation id (Enix's semantic-ui.md §Relocation) -- empty on an actable row means the wire sink withholds its verb (FLAG_BAD_ID), never a positional/derived id (PRISM_ABI_MAJOR 3) */
} PrismMenuItemDesc;

/* ── controls — slice 1 (FROZEN; regenerated symbol-for-symbol) — constructors return NULL on failure;
 *    see prism_tree_last_error ───────────────────────────────────────────────────────────────────── */
PrismControl* prism_textblock_new(PrismTree* t, const uint8_t* ptr, size_t len);
int32_t       prism_textblock_set_text(PrismControl* c, const uint8_t* ptr, size_t len); /* PRISM_ERR_STATE while bound */
int32_t       prism_textblock_get_text(PrismControl* c, const uint8_t** out_ptr, size_t* out_len); /* reads through a bound signal */
int32_t       prism_textblock_bind_text(PrismControl* c, PrismSignal* str_sig);   /* PRISM_ERR_KIND if not a str signal; PRISM_ERR_FULL at PRISM_MAX_SUBS */
int32_t       prism_textblock_unbind_text(PrismControl* c);
int32_t       prism_textblock_set_fg(PrismControl* c, uint8_t color);
int32_t       prism_textblock_set_wrap(PrismControl* c, uint8_t on);   /* 0 = one clipped row (default), nonzero = word-wrap to the arranged width; re-measures */


PrismControl* prism_button_new(PrismTree* t, const uint8_t* ptr, size_t len);
/* Convenience: register PRISM_VERB_INVOKE with PRISM_CAP_PUBLIC (== prism_control_add_action). */
int32_t       prism_button_on_click(PrismControl* c, prism_action_fn fn);

PrismControl* prism_checkbox_new(PrismTree* t, const uint8_t* ptr, size_t len, uint8_t checked);
/* Fires on_change only if the value changed (so an on_change that writes the same value is a no-op;
 * one that writes the OPPOSITE value recurses — caller error). */
int32_t       prism_checkbox_set_checked(PrismControl* c, uint8_t checked);
int32_t       prism_checkbox_get_checked(PrismControl* c, uint8_t* out_checked);
int32_t       prism_checkbox_on_change(PrismControl* c, prism_bool_fn fn);

/* Children are copied into the tree's arena at construction (a retained tree; no add/remove). A child
 * may appear under exactly one parent and must belong to the same tree — else NULL + PRISM_ERR_ARG. */
PrismControl* prism_stackpanel_new(PrismTree* t, uint8_t orientation, PrismControl* const* children, size_t n);
PrismControl* prism_border_new(PrismTree* t, PrismControl* child);
int32_t       prism_border_set_fg(PrismControl* c, uint8_t color);

/* ── controls — new (mechanical, ABI minor 1) ──────────────────────────────────────────────────────── */
PrismControl* prism_avatar_new(PrismTree* t, const uint8_t* ptr, size_t len);

PrismControl* prism_spinner_new(PrismTree* t);

PrismControl* prism_progressbar_new(PrismTree* t, const uint8_t* ptr, size_t len);
int32_t prism_progressbar_set_value(PrismControl* c, float v);
int32_t prism_progressbar_bind_value(PrismControl* c, PrismSignal* sig);
int32_t prism_progressbar_unbind_value(PrismControl* c);

PrismControl* prism_slider_new(PrismTree* t, float min, float max, float step, float value);
int32_t prism_slider_set_value(PrismControl* c, float v);
int32_t prism_slider_bind_value(PrismControl* c, PrismSignal* sig);
int32_t prism_slider_unbind_value(PrismControl* c);
int32_t prism_slider_on_change(PrismControl* c, prism_f32_fn fn);

PrismControl* prism_scrollbar_new(PrismTree* t, uint8_t orientation);
int32_t prism_scrollbar_set_value(PrismControl* c, float v);
int32_t prism_scrollbar_bind_value(PrismControl* c, PrismSignal* sig);
int32_t prism_scrollbar_unbind_value(PrismControl* c);
int32_t prism_scrollbar_on_change(PrismControl* c, prism_f32_fn fn);

PrismControl* prism_stepper_new(PrismTree* t, uint32_t step_count, uint32_t current);
int32_t prism_stepper_set_current(PrismControl* c, uint32_t v);
int32_t prism_stepper_bind_step(PrismControl* c, PrismSignal* sig);
int32_t prism_stepper_unbind_step(PrismControl* c);
int32_t prism_stepper_on_change(PrismControl* c, prism_u32_fn fn);

PrismControl* prism_calendar_new(PrismTree* t, uint16_t year, uint8_t month);
int32_t prism_calendar_bind_day(PrismControl* c, PrismSignal* sig);
int32_t prism_calendar_unbind_day(PrismControl* c);

PrismControl* prism_groupbox_new(PrismTree* t, const uint8_t* ptr, size_t len, PrismControl* child);

PrismControl* prism_mount_new(PrismTree* t, PrismControl* child);
int32_t prism_mount_set_child(PrismControl* c, PrismControl* v);

PrismControl* prism_canvas_new(PrismTree* t, PrismControl* const* children, size_t n);

PrismControl* prism_splitview_new(PrismTree* t, PrismControl* first, PrismControl* second);
int32_t prism_splitview_set_ratio(PrismControl* c, float v);

PrismControl* prism_windowleaf_new(PrismTree* t, uint32_t handle, uint32_t incarnation);

PrismControl* prism_tag_new(PrismTree* t, const uint8_t* ptr, size_t len);

PrismControl* prism_separator_new(PrismTree* t, uint8_t orientation);

PrismControl* prism_badge_new(PrismTree* t, const uint8_t* ptr, size_t len);

PrismControl* prism_tooltip_new(PrismTree* t, const uint8_t* ptr, size_t len);

PrismControl* prism_numericupdown_new(PrismTree* t, float min, float max, float step, float value);
int32_t prism_numericupdown_set_value(PrismControl* c, float v);
int32_t prism_numericupdown_bind_value(PrismControl* c, PrismSignal* sig);
int32_t prism_numericupdown_unbind_value(PrismControl* c);
int32_t prism_numericupdown_on_change(PrismControl* c, prism_f32_fn fn);

PrismControl* prism_pagination_new(PrismTree* t, uint32_t page_count, uint32_t current);
int32_t prism_pagination_set_page(PrismControl* c, uint32_t v);
int32_t prism_pagination_bind_page(PrismControl* c, PrismSignal* sig);
int32_t prism_pagination_unbind_page(PrismControl* c);
int32_t prism_pagination_on_change(PrismControl* c, prism_u32_fn fn);

PrismControl* prism_datepicker_new(PrismTree* t, uint16_t year, uint8_t month, uint8_t day);

PrismControl* prism_card_new(PrismTree* t, const uint8_t* ptr, size_t len, PrismControl* child);

PrismControl* prism_expander_new(PrismTree* t, const uint8_t* ptr, size_t len, PrismControl* content);

PrismControl* prism_popup_new(PrismTree* t, PrismControl* child);

PrismControl* prism_dockpanel_new(PrismTree* t, PrismControl* const* children, size_t n);

PrismControl* prism_uniformgrid_new(PrismTree* t, PrismControl* const* children, size_t n);

PrismControl* prism_wrappanel_new(PrismTree* t, PrismControl* const* children, size_t n);

PrismControl* prism_rebar_new(PrismTree* t, PrismControl* const* children, size_t n);

PrismControl* prism_toolbar_new(PrismTree* t, PrismControl* const* children, size_t n);

PrismControl* prism_tilebox_new(PrismTree* t, uint8_t orientation);

PrismControl* prism_image_new(PrismTree* t, const uint8_t* ptr, size_t len);

PrismControl* prism_timepicker_new(PrismTree* t, uint8_t hour, uint8_t minute);
int32_t prism_timepicker_set_hour(PrismControl* c, uint8_t v);
int32_t prism_timepicker_set_minute(PrismControl* c, uint8_t v);
int32_t prism_timepicker_bind_hour(PrismControl* c, PrismSignal* sig);
int32_t prism_timepicker_unbind_hour(PrismControl* c);
int32_t prism_timepicker_bind_minute(PrismControl* c, PrismSignal* sig);
int32_t prism_timepicker_unbind_minute(PrismControl* c);
int32_t prism_timepicker_on_change(PrismControl* c, prism_u8u8_fn fn);

PrismControl* prism_colorpicker_new(PrismTree* t, uint8_t selected);
int32_t prism_colorpicker_on_change(PrismControl* c, prism_u8enum_fn fn);

PrismControl* prism_combobox_new(PrismTree* t, const uint8_t* ptr, size_t len, const uint8_t* const* items_ptrs, const size_t* items_lens, size_t items_n);
int32_t prism_combobox_set_index(PrismControl* c, uint32_t v);
int32_t prism_combobox_bind_index(PrismControl* c, PrismSignal* sig);
int32_t prism_combobox_unbind_index(PrismControl* c);
int32_t prism_combobox_on_change(PrismControl* c, prism_u32_fn fn);

PrismControl* prism_completionpopup_new(PrismTree* t, const uint8_t* const* candidates_ptrs, const size_t* candidates_lens, size_t candidates_n);

PrismControl* prism_statusbar_new(PrismTree* t, const uint8_t* const* panes_ptrs, const size_t* panes_lens, size_t panes_n);

PrismControl* prism_propertygrid_new(PrismTree* t, const PrismPropertyRow* rows, size_t rows_n);

PrismControl* prism_richtext_new(PrismTree* t, const PrismRichTextRun* runs, size_t runs_n);
int32_t prism_richtext_set_wrap(PrismControl* c, uint8_t v);

PrismControl* prism_tabcontrol_new(PrismTree* t, const PrismTabPage* pages, size_t pages_n);
int32_t prism_tabcontrol_set_selected(PrismControl* c, uint32_t v);
int32_t prism_tabcontrol_bind_selected(PrismControl* c, PrismSignal* sig);
int32_t prism_tabcontrol_unbind_selected(PrismControl* c);

PrismControl* prism_grid_new(PrismTree* t, const PrismGridTrack* cols, size_t cols_n, const PrismGridTrack* rows, size_t rows_n, PrismControl* const* children, size_t n, const PrismGridPos* placement, size_t placement_n);

/* ── TextInput (class B hand adapter, 01M1ST0DP) — TextInputTyped(PRISM_TEXTINPUT_CAP) ────────────── */
#define PRISM_TEXTINPUT_CAP 256u  /* the text's capacity in bytes */
PrismControl* prism_textinput_new(PrismTree* t);
int32_t       prism_textinput_set_text(PrismControl* c, const uint8_t* ptr, size_t len); /* PRISM_ERR_ARG if len > PRISM_TEXTINPUT_CAP (the inline buffer's capacity) */
int32_t       prism_textinput_get_text(PrismControl* c, const uint8_t** out_ptr, size_t* out_len);
int32_t       prism_textinput_bind_output(PrismControl* c, PrismSignal* str_sig);   /* OUTBOUND: the control WRITES this signal on every edit */
int32_t       prism_textinput_unbind_output(PrismControl* c);
int32_t       prism_textinput_on_change(PrismControl* c, prism_str_fn fn);   /* fires on every edit, carrying the current text */
int32_t       prism_textinput_on_submit(PrismControl* c, prism_str_fn fn);  /* Enter fires this and is consumed; unset, Enter passes through */
int32_t       prism_textinput_set_mask(PrismControl* c, uint8_t mask);      /* 1 = passphrase mode (every face shows one '*' per grapheme cluster) */
int32_t       prism_textinput_set_fg(PrismControl* c, uint8_t color);

/* ── TextArea (class B hand adapter, 01M1ST0DP) — TextAreaTyped(PRISM_TEXTAREA_CAP) ──────────────── */
#define PRISM_TEXTAREA_CAP 4096u  /* the text's capacity in bytes ('\n' included) */
PrismControl* prism_textarea_new(PrismTree* t);
int32_t       prism_textarea_set_text(PrismControl* c, const uint8_t* ptr, size_t len); /* PRISM_ERR_ARG if len > PRISM_TEXTAREA_CAP; no line limits */
int32_t       prism_textarea_get_text(PrismControl* c, const uint8_t** out_ptr, size_t* out_len); /* '\n'-separated; borrowed, valid until the next mutation of this control */
int32_t       prism_textarea_bind_output(PrismControl* c, PrismSignal* str_sig);   /* OUTBOUND: the text, written on every change */
int32_t       prism_textarea_unbind_output(PrismControl* c);
int32_t       prism_textarea_on_change(PrismControl* c, prism_str_fn fn);   /* fires on every change, carrying the text */
int32_t       prism_textarea_set_follow_tail(PrismControl* c, uint8_t follow_tail);  /* log stance: scroll-to-end on push */
int32_t       prism_textarea_set_read_only(PrismControl* c, uint8_t read_only);
int32_t       prism_textarea_append_line(PrismControl* c, const uint8_t* ptr, size_t len); /* log append: drops the oldest lines when the text would exceed the capacity */
/* ── Console (class B hand adapter, 01M1ST0DP) — ConsoleTyped(64, 256, 256) ───────────────────────── */
PrismControl* prism_console_new(PrismTree* t);
int32_t       prism_console_append(PrismControl* c, const uint8_t* ptr, size_t len);      /* appends to the current partial line */
int32_t       prism_console_appendline(PrismControl* c, const uint8_t* ptr, size_t len);  /* writes a complete standalone line */
int32_t       prism_console_line_count(PrismControl* c, uint32_t* out_count);
int32_t       prism_console_get_line(PrismControl* c, uint32_t index, const uint8_t** out_ptr, size_t* out_len); /* oldest=0..line_count-1; borrowed until the ring evicts this slot */
int32_t       prism_console_flush(PrismControl* c);  /* commits the partial head line WITHOUT writing more text; a no-op (no new line) when nothing is partial */
int32_t       prism_console_scroll_up(PrismControl* c, uint32_t n);
int32_t       prism_console_scroll_down(PrismControl* c, uint32_t n);
int32_t       prism_console_set_prompt(PrismControl* c, const uint8_t* ptr, size_t len);
int32_t       prism_console_on_submit(PrismControl* c, prism_str_fn fn);  /* Enter on the input line: fires with the submitted text, then the input clears */

/* ── Repl (class B hand adapter, 01M1ST0DP) — ReplTyped(64, 256, 256, 50, 256) ────────────────────────
 * on_eval landed 01M1SZMYSK (prism_eval_fn). The popup-completion seam (01M28J4W2) is REPL-OWNED: the
 * library allocates its own CompletionPopup on the first prism_repl_on_candidates registration and wires
 * it directly into the tree's overlay. See tools/frozen/repl.zig.txt's header comment. ─────────────── */
PrismControl* prism_repl_new(PrismTree* t);
int32_t       prism_repl_append(PrismControl* c, const uint8_t* ptr, size_t len);
int32_t       prism_repl_appendline(PrismControl* c, const uint8_t* ptr, size_t len);
int32_t       prism_repl_line_count(PrismControl* c, uint32_t* out_count);
int32_t       prism_repl_set_prompt(PrismControl* c, const uint8_t* ptr, size_t len);
int32_t       prism_repl_hist_count(PrismControl* c, uint32_t* out_count);
int32_t       prism_repl_get_hist(PrismControl* c, uint32_t index, const uint8_t** out_ptr, size_t* out_len); /* oldest=0..hist_count-1 */
int32_t       prism_repl_bind_output(PrismControl* c, PrismSignal* str_sig);  /* OUTBOUND: a value carrier set to the last submitted command; an identical repeat submit does not notify -- on_eval is the per-submit event */
int32_t       prism_repl_unbind_output(PrismControl* c);
int32_t       prism_repl_on_eval(PrismControl* c, prism_eval_fn fn);
/* Wire (non-NULL) or unwire (NULL) the popup-completion seam: non-NULL allocates (once) + wires a
 * Repl-owned CompletionPopup into the tree's overlay; NULL unwires (closing an open popup). */
int32_t       prism_repl_on_candidates(PrismControl* c, prism_strlist_fn fn);
/* The Repl-owned popup's handle (adopt it once). PRISM_ERR_STATE while the seam is unwired. */
PrismControl* prism_repl_popup(PrismControl* c);
/* Suffix completion: one string via prism_eval_fn's out-buffer convention. A SEPARATE slot from
 * prism_repl_on_eval -- on_eval fires on submit, on_complete on Tab (when the popup seam is unwired). */
int32_t       prism_repl_on_complete(PrismControl* c, prism_eval_fn fn);
/* Route one key through the control's own on_keystroke directly (mirrors prism_treeview_key), focused or not.
 * prism_tree_key already reaches a FOCUSED Repl (it wants Tab, so the focus ring offers it Tab before cycling
 * focus); this export is for driving a Repl that is not the focused control. */
int32_t       prism_repl_key(PrismControl* c, uint32_t key, uint8_t* out_consumed);

/* ── RadioButton (class D hand adapter, 01M1ST0E4) — group is a u32/usize PrismSignal, shared by every
 *    radio in the group; PRISM_ERR_KIND if `group` is not a u32 signal; each radio subscribes to it, so a
 *    group holds at most PRISM_MAX_SUBS radios (one more: prism_radiobutton_new is NULL with PRISM_ERR_FULL).
 *    A radio group is named by naming the container that holds its radios (prism_control_set_name) or by a GroupBox ─────────────────────────── */
PrismControl* prism_radiobutton_new(PrismTree* t, const uint8_t* ptr, size_t len, uint32_t index, PrismSignal* group);
int32_t       prism_radiobutton_on_change(PrismControl* c, prism_u32_fn fn);  /* fires when THIS radio becomes selected */
int32_t       prism_radiobutton_set_fg(PrismControl* c, uint8_t color);

/* ── RemotePane (class D hand adapter, 01M1ST0E4) — caps is a tree-owned COPY made at construction ─── */
PrismControl* prism_remotepane_new(PrismTree* t, uint32_t handle, const uint16_t* caps, size_t n);
int32_t       prism_remotepane_set_projection(PrismControl* c, const uint8_t* ptr, size_t len); /* bytes need not outlive the call */
int32_t       prism_remotepane_is_truncated(PrismControl* c, uint8_t* out_truncated);

/* ── ScrollViewer (class D hand adapter, 01M1ST0E4) — child is parented like Border/GroupBox/Card ──── */
PrismControl* prism_scrollviewer_new(PrismTree* t, PrismControl* child);
int32_t       prism_scrollviewer_set_scroll(PrismControl* c, uint16_t x, uint16_t y);
int32_t       prism_scrollviewer_ensure_visible(PrismControl* c, uint16_t y, uint16_t h);
int32_t       prism_scrollviewer_set_show_scrollbar(PrismControl* c, uint8_t show);

/* ── Accordion (class C hand adapter, 01M1SZMYSK) — a []Section retained MUTABLE arena copy; see
 *    tools/frozen/accordion.zig.txt's header comment for the back-pointer fixup this ctor performs ──── */
#define PRISM_MAX_ACCORDION_SECTIONS 16u  /* sections_n beyond this is PRISM_ERR_ARG (Accordion's fixed section array) */
PrismControl* prism_accordion_new(PrismTree* t, const PrismSectionDesc* sections, size_t sections_n, uint8_t single_expand);
int32_t       prism_accordion_toggle(PrismControl* c, uint32_t index);      /* expand<->collapse; single_expand collapses the others */
int32_t       prism_accordion_expanded(PrismControl* c, uint32_t index, uint8_t* out_expanded);

/* ── TreeView (class C hand adapter, 01M1SZMYSK) — a FLATTENED pre-order, depth-tagged forest (the same
 *    shape the native `.tree` widget projection already uses) rebuilt into the real recursive TreeNode
 *    tree; `has_children` is never sent (implicit: a node is a branch iff the next row is deeper) ────── */
PrismControl* prism_treeview_new(PrismTree* t, const PrismTreeNodeDesc* nodes, size_t nodes_n);
int32_t       prism_treeview_set_cursor(PrismControl* c, uint32_t row_index);     /* visible-row index; PRISM_ERR_ARG if out of range */
int32_t       prism_treeview_row_count(PrismControl* c, uint32_t* out_count);     /* currently-visible rows (collapsed subtrees pruned) */
/* Route one key through the control's own on_keystroke: Up/Down move the cursor, Left/Right collapse/expand
 * (or step to parent/first child), Enter/Space toggle the branch under the cursor. */
int32_t       prism_treeview_key(PrismControl* c, uint32_t key, uint8_t* out_consumed);
/* The context-request hook (prism_row_context_fn, ABI minor 11): fires on a right-click or the Menu key on the
 * tree with the VISIBLE row (the index prism_treeview_set_cursor takes; PRISM_ROW_NONE on the blank area or an
 * empty tree) and a point a menu can open at; the tree has already moved its cursor to the row. One per control;
 * registering replaces, NULL clears it (the request then continues outward and the platform keeps its default). */
int32_t       prism_treeview_on_context(PrismControl* c, prism_row_context_fn fn);
/* ── List (class C hand adapter, 01M1SZMYSK) — init needs an allocator (like TreeView/TableView) ───── */
PrismControl* prism_list_new(PrismTree* t, const uint8_t* const* items_ptrs, const size_t* items_lens, size_t items_n);
/* has_value = 0 clears the selection; confirm != 0 also fires on_confirm. PRISM_ERR_STATE while selected
 * is bound (bind_selected) -- unbind first, or write through the signal. */
int32_t       prism_list_set_selected(PrismControl* c, uint8_t has_value, uint32_t idx, uint8_t confirm);
int32_t       prism_list_bind_selected(PrismControl* c, PrismSignal* sig);   /* PrismSignal must be a u32 signal */
int32_t       prism_list_unbind_selected(PrismControl* c);
int32_t       prism_list_on_confirm(PrismControl* c, prism_index_fn fn);    /* Enter, or a click, on a row */
/* The context request (a right-click or the Menu key / Shift+F10), new at PRISM_ABI_MINOR 3: prism_tableview_on_context's
 * twin, the same prism_row_context_fn. `row` is the row asked about (a right-clicked row is selected first) or
 * PRISM_ROW_NONE (the frame, below the rows, a keyboard request with nothing selected). NULL removes the hook. */
int32_t       prism_list_on_context(PrismControl* c, prism_row_context_fn fn);

/* ── TableView (class C hand adapter, 01M1SZMYSK; control columns 01M28J533) — init needs an allocator;
 *    cells cross as a FLAT (ptrs, lens, n = rows_n * cols_n) triple, sliced into cols_n-wide rows on the
 *    native side. `buttons` makes a column a CONTROL column (an embedded interactive Button per cell,
 *    prism's DataGridViewButtonColumn): one descriptor per cell, keyed by (row, col). A column mentioned
 *    by any descriptor must be covered contiguously from row 0 -- exactly rows 0..k-1, each once, k <=
 *    rows_n (rows past k stay text cells) -- else PRISM_ERR_ARG; `prism.Column.buttons` is a slice
 *    parallel to the rows and has no representation for a hole, so a gap would silently become another
 *    row's button. Pass NULL/0 for a table of text columns only. A fired cell reports through the ONE
 *    callback registered by prism_tableview_on_cell_invoke. ── */
PrismControl* prism_tableview_new(PrismTree* t, const PrismTableColumnDesc* cols, size_t cols_n,
                                   const uint8_t* const* cell_ptrs, const size_t* cell_lens, size_t cells_n,
                                   size_t rows_n, const PrismCellButtonDesc* buttons, size_t buttons_n);
/* The per-CELL invoke hook (prism_cell_fn): fires with the DATA row and column of the cell button that
 * was pressed (pointer) or activated (Enter on the cell cursor), cap-checked first. One per control;
 * registering replaces. Registering AFTER construction is the normal case -- every cell's trampoline is
 * installed at construction and reads this slot when it fires. */
int32_t       prism_tableview_on_cell_invoke(PrismControl* c, prism_cell_fn fn);
/* The context-request hook (prism_row_context_fn, ABI minor 7): fires on a right-click or the Menu key on the
 * table with the DATA row (or PRISM_ROW_NONE) and a point a menu can open at. One per control; registering
 * replaces, NULL clears it (the request then continues outward and the platform keeps its default). */
int32_t       prism_tableview_on_context(PrismControl* c, prism_row_context_fn fn);
/* Part styles (A1): column `col`'s data cells and the header row take fg/bg (prism_color, 0 = unset). PRISM_ERR_ARG for a
 * column past the last or a byte that is not a colour. Row style over both: prism_control_on_row_style. */
int32_t       prism_tableview_set_column_style(PrismControl* c, uint32_t col, uint8_t fg, uint8_t bg);
int32_t       prism_tableview_set_header_style(PrismControl* c, uint8_t fg, uint8_t bg);
int32_t       prism_tableview_set_row_cursor(PrismControl* c, uint32_t row_index);   /* a DISPLAY position (sorted order), not a data row; PRISM_ERR_ARG if out of range */
int32_t       prism_tableview_click_header(PrismControl* c, uint32_t col_index);     /* toggle/activate sort on that column; PRISM_ERR_ARG if out of range */
/* Route one key through the control's own on_keystroke: Up/Down move the row cursor, Left/Right the column
 * cursor, Enter activates a control-column cell, 's' sorts on the cursor column. */
int32_t       prism_tableview_key(PrismControl* c, uint32_t key, uint8_t* out_consumed);
/* ── Breadcrumb (class C hand adapter, 01M1SZMYSK) — no on_keystroke/on_pointer of its own; the host drives
 *    activation via prism_breadcrumb_activate (cap-checked: the control's own activate, the path its semantic
 *    invoke stubs take), which fires on_invoke ─────────── */
PrismControl* prism_breadcrumb_new(PrismTree* t, const PrismSegmentDesc* segments, size_t segments_n);
int32_t       prism_breadcrumb_on_invoke(PrismControl* c, prism_index_fn fn);
int32_t       prism_breadcrumb_activate(PrismControl* c, uint32_t index, const uint16_t* caps, size_t n);

/* ── ContextMenu (class C hand adapter, 01M1SZMYSK; submenu cascade 01M28J4MT, c-abi.md §9b) ──────────
 * One §3a flat pre-order, depth-tagged array carries the WHOLE menu tree; the library rebuilds it into
 * the cap-carrying submenu tree, attenuating each row's cap against its parent branch's. ────────────── */
PrismControl* prism_contextmenu_new(PrismTree* t, const PrismMenuItemDesc* items, size_t items_n);
/* Registered on the ROOT; reports the fired row's §3a flat index at any depth. PRISM_ERR_STATE on a
 * cascade child (prism_contextmenu_open_submenu's return). */
int32_t       prism_contextmenu_on_invoke(PrismControl* c, prism_index_fn fn);
int32_t       prism_contextmenu_move(PrismControl* c, int32_t delta);        /* +1 down, -1 up; wraps, skips separators */
int32_t       prism_contextmenu_activate(PrismControl* c, const uint16_t* caps, size_t n, uint8_t* out_fired);
/* The highlighted row, or UINT32_MAX when nothing is (a menu opened without the keyboard). */
int32_t       prism_contextmenu_highlight(PrismControl* c, uint32_t* out_index);
/* Push the ROOT menu `c` at rectFor(items, ax, ay, area) (the library sizes it). PRISM_ERR_STATE on a
 * cascade child, on a root already in the overlay, or before any prism_tree_layout/_frame. */
int32_t       prism_contextmenu_open(PrismControl* c, uint16_t ax, uint16_t ay);
/* Open the highlighted branch's child beside `c`'s own overlay entry, returning the child's handle -- the
 * SAME handle on every open of that branch (one child Node per branch row, reused). PRISM_ERR_STATE: `c`
 * not in the overlay, or highlight not a selectable branch. PRISM_ERR_DENIED: the branch cap not held.
 * PRISM_ERR_FULL: PRISM_MAX_OVERLAYS. Opening a DIFFERENT branch of `c` first closes the cascade already
 * open from `c`; reopening the branch already open returns its handle unchanged. */
PrismControl* prism_contextmenu_open_submenu(PrismControl* c, const uint16_t* caps, size_t n);
/* Close the cascade opened FROM `c`: its open child and everything that child opened. PRISM_OK when
 * nothing is open. Closing the topmost (key-owning) menu itself is plain prism_tree_overlay_pop. */
int32_t       prism_contextmenu_close_submenu(PrismControl* c);

/* A scope over one child (c-abi.md §9k): everything under it draws with the palette, an outer theme's non-colour
 * fields kept, and a control's own style still wins inside. `theme` is a prism_theme preset (its eight colours);
 * _new_colors takes `colors[8]` as prism_color values in prism_color_token order (bg, fg, accent, danger, hover,
 * border, bevel_light, bevel_dark), n must be PRISM_PIXEL_COLORS (8). A garbage tag or colour is NULL + PRISM_ERR_ARG. */
PrismControl* prism_themed_new(PrismTree* t, PrismControl* child, uint8_t theme);
PrismControl* prism_themed_new_colors(PrismTree* t, PrismControl* child, const uint8_t* colors, size_t n);
/* ── physical keys (c-abi.md §9e, ABI minor 3) -- GENERATED from prism.Key; ordinals are append-only ─── */
/* prism_tree_key_edge's `key`, and the `keycode` of PRISM_CHORD (a keystroke, prism_tree_key). Names the key by its US-layout legend (the W3C UI Events `code` set), never
 * the character it types. An ordinal outside this set is PRISM_ERR_ARG. */
enum prism_key {
    PRISM_KEYCODE_A = 0,
    PRISM_KEYCODE_B = 1,
    PRISM_KEYCODE_C = 2,
    PRISM_KEYCODE_D = 3,
    PRISM_KEYCODE_E = 4,
    PRISM_KEYCODE_F = 5,
    PRISM_KEYCODE_G = 6,
    PRISM_KEYCODE_H = 7,
    PRISM_KEYCODE_I = 8,
    PRISM_KEYCODE_J = 9,
    PRISM_KEYCODE_K = 10,
    PRISM_KEYCODE_L = 11,
    PRISM_KEYCODE_M = 12,
    PRISM_KEYCODE_N = 13,
    PRISM_KEYCODE_O = 14,
    PRISM_KEYCODE_P = 15,
    PRISM_KEYCODE_Q = 16,
    PRISM_KEYCODE_R = 17,
    PRISM_KEYCODE_S = 18,
    PRISM_KEYCODE_T = 19,
    PRISM_KEYCODE_U = 20,
    PRISM_KEYCODE_V = 21,
    PRISM_KEYCODE_W = 22,
    PRISM_KEYCODE_X = 23,
    PRISM_KEYCODE_Y = 24,
    PRISM_KEYCODE_Z = 25,
    PRISM_KEYCODE_DIGIT0 = 26,
    PRISM_KEYCODE_DIGIT1 = 27,
    PRISM_KEYCODE_DIGIT2 = 28,
    PRISM_KEYCODE_DIGIT3 = 29,
    PRISM_KEYCODE_DIGIT4 = 30,
    PRISM_KEYCODE_DIGIT5 = 31,
    PRISM_KEYCODE_DIGIT6 = 32,
    PRISM_KEYCODE_DIGIT7 = 33,
    PRISM_KEYCODE_DIGIT8 = 34,
    PRISM_KEYCODE_DIGIT9 = 35,
    PRISM_KEYCODE_BACKQUOTE = 36,
    PRISM_KEYCODE_MINUS = 37,
    PRISM_KEYCODE_EQUAL = 38,
    PRISM_KEYCODE_BRACKET_LEFT = 39,
    PRISM_KEYCODE_BRACKET_RIGHT = 40,
    PRISM_KEYCODE_BACKSLASH = 41,
    PRISM_KEYCODE_SEMICOLON = 42,
    PRISM_KEYCODE_QUOTE = 43,
    PRISM_KEYCODE_COMMA = 44,
    PRISM_KEYCODE_PERIOD = 45,
    PRISM_KEYCODE_SLASH = 46,
    PRISM_KEYCODE_SPACE = 47,
    PRISM_KEYCODE_ENTER = 48,
    PRISM_KEYCODE_TAB = 49,
    PRISM_KEYCODE_BACKSPACE = 50,
    PRISM_KEYCODE_ESCAPE = 51,
    PRISM_KEYCODE_F1 = 52,
    PRISM_KEYCODE_F2 = 53,
    PRISM_KEYCODE_F3 = 54,
    PRISM_KEYCODE_F4 = 55,
    PRISM_KEYCODE_F5 = 56,
    PRISM_KEYCODE_F6 = 57,
    PRISM_KEYCODE_F7 = 58,
    PRISM_KEYCODE_F8 = 59,
    PRISM_KEYCODE_F9 = 60,
    PRISM_KEYCODE_F10 = 61,
    PRISM_KEYCODE_F11 = 62,
    PRISM_KEYCODE_F12 = 63,
    PRISM_KEYCODE_ARROW_UP = 64,
    PRISM_KEYCODE_ARROW_DOWN = 65,
    PRISM_KEYCODE_ARROW_LEFT = 66,
    PRISM_KEYCODE_ARROW_RIGHT = 67,
    PRISM_KEYCODE_INSERT = 68,
    PRISM_KEYCODE_DELETE = 69,
    PRISM_KEYCODE_HOME = 70,
    PRISM_KEYCODE_END = 71,
    PRISM_KEYCODE_PAGE_UP = 72,
    PRISM_KEYCODE_PAGE_DOWN = 73,
    PRISM_KEYCODE_SHIFT_LEFT = 74,
    PRISM_KEYCODE_SHIFT_RIGHT = 75,
    PRISM_KEYCODE_CONTROL_LEFT = 76,
    PRISM_KEYCODE_CONTROL_RIGHT = 77,
    PRISM_KEYCODE_ALT_LEFT = 78,
    PRISM_KEYCODE_ALT_RIGHT = 79,
    PRISM_KEYCODE_META_LEFT = 80,
    PRISM_KEYCODE_META_RIGHT = 81,
    PRISM_KEYCODE_CAPS_LOCK = 82,
    PRISM_KEYCODE_NUMPAD0 = 83,
    PRISM_KEYCODE_NUMPAD1 = 84,
    PRISM_KEYCODE_NUMPAD2 = 85,
    PRISM_KEYCODE_NUMPAD3 = 86,
    PRISM_KEYCODE_NUMPAD4 = 87,
    PRISM_KEYCODE_NUMPAD5 = 88,
    PRISM_KEYCODE_NUMPAD6 = 89,
    PRISM_KEYCODE_NUMPAD7 = 90,
    PRISM_KEYCODE_NUMPAD8 = 91,
    PRISM_KEYCODE_NUMPAD9 = 92,
    PRISM_KEYCODE_NUMPAD_ADD = 93,
    PRISM_KEYCODE_NUMPAD_SUBTRACT = 94,
    PRISM_KEYCODE_NUMPAD_MULTIPLY = 95,
    PRISM_KEYCODE_NUMPAD_DIVIDE = 96,
    PRISM_KEYCODE_NUMPAD_DECIMAL = 97,
    PRISM_KEYCODE_NUMPAD_ENTER = 98,
    PRISM_KEYCODE_NUMPAD_EQUAL = 99,
    PRISM_KEYCODE_INTL_BACKSLASH = 100,
    PRISM_KEYCODE_INTL_RO = 101,
    PRISM_KEYCODE_CONTEXT_MENU = 102,
};
/* prism_tree_key_edge's `action`. */
enum prism_key_action {
    PRISM_KEY_ACTION_DOWN = 0,
    PRISM_KEY_ACTION_REPEAT = 1,
    PRISM_KEY_ACTION_UP = 2,
};
/* prism_tree_key_edge's `mods`: a bit set; any other bit is PRISM_ERR_ARG. */
#define PRISM_MOD_SHIFT 0x01u
#define PRISM_MOD_CTRL 0x02u
#define PRISM_MOD_ALT 0x04u
#define PRISM_MOD_META 0x08u

/* ── the pointer stream (c-abi.md §9d, ABI minor 4) -- GENERATED from prism.PointerKind / MouseButton /
 * WheelUnit / PointerFlags; ordinals and bits are append-only ─────────────────────────────────── */
/* prism_tree_pointer_event's `kind`. `cancel` is a gesture taken away: held buttons are released. */
enum prism_pointer_kind {
    PRISM_POINTER_KIND_MOVE = 0,
    PRISM_POINTER_KIND_DOWN = 1,
    PRISM_POINTER_KIND_UP = 2,
    PRISM_POINTER_KIND_LEAVE = 3,
    PRISM_POINTER_KIND_CANCEL = 4,
    PRISM_POINTER_KIND_CONTEXT = 5,
};
/* prism_tree_pointer_event's `button`: the one a down or up is for. */
enum prism_pointer_button {
    PRISM_POINTER_BUTTON_PRIMARY = 0,
    PRISM_POINTER_BUTTON_SECONDARY = 1,
    PRISM_POINTER_BUTTON_MIDDLE = 2,
};
/* prism_tree_pointer_wheel's `unit`. line and page deltas are in 120ths of a unit; pixel is surface pixels. */
enum prism_wheel_unit {
    PRISM_WHEEL_UNIT_LINE = 0,
    PRISM_WHEEL_UNIT_PIXEL = 1,
    PRISM_WHEEL_UNIT_PAGE = 2,
};
/* prism_tree_pointer_event's `buttons`: the mask held AFTER the event; any other bit is PRISM_ERR_ARG. */
#define PRISM_BUTTONS_PRIMARY 0x01u
#define PRISM_BUTTONS_SECONDARY 0x02u
#define PRISM_BUTTONS_MIDDLE 0x04u
/* prism_tree_pointer_event's `*out_flags` bits. */
#define PRISM_POINTER_HIT 0x01u
#define PRISM_POINTER_HOVER_CHANGED 0x02u
#define PRISM_POINTER_CONSUMED 0x04u
#define PRISM_POINTER_CAPTURED 0x08u

/* ── signals — the four kinds the control set binds (census 2026-09-05: str ×4 controls, u32/usize ×5,
 *    f32 ×4, u8 ×3; no control binds bool or i32). u32 carries prism's usize indices. ─────────────── */
PrismSignal* prism_signal_str_new(PrismTree* t, const uint8_t* ptr, size_t len);
int32_t      prism_signal_str_set(PrismSignal* s, const uint8_t* ptr, size_t len);   /* copies (staged; may alias get); no-op write is silent */
int32_t      prism_signal_str_get(PrismSignal* s, const uint8_t** out_ptr, size_t* out_len);
PrismSignal* prism_signal_u8_new(PrismTree* t, uint8_t v);
int32_t      prism_signal_u8_set(PrismSignal* s, uint8_t v);
int32_t      prism_signal_u8_get(PrismSignal* s, uint8_t* out_v);
PrismSignal* prism_signal_u32_new(PrismTree* t, uint32_t v);
int32_t      prism_signal_u32_set(PrismSignal* s, uint32_t v);
int32_t      prism_signal_u32_get(PrismSignal* s, uint32_t* out_v);
PrismSignal* prism_signal_f32_new(PrismTree* t, float v);
int32_t      prism_signal_f32_set(PrismSignal* s, float v);
int32_t      prism_signal_f32_get(PrismSignal* s, float* out_v);

/* ── the headless seam (c-abi.md §9) ───────────────────────────────────────────────────────────── */
/* Measure + arrange `root` (must belong to `t`) into a tree-owned cell Surface of w×h (cell layout
 * metrics, default theme) and render it. Re-callable; a different size reallocates the Surface AND
 * forces a full relayout + repaint (Scheduler.invalidateAll — a per-subtree memo would otherwise leave the
 * fresh Surface blank). */
int32_t prism_tree_layout(PrismTree* t, PrismControl* root, uint16_t w, uint16_t h);
/* One frame over the last laid-out root with Scheduler.frame semantics: measure if measure-dirty (a bound
 * TextBlock's text change IS measure-dirty), arrange if arrange-dirty, clear + render if visual-dirty;
 * nothing if the tree is clean. *out_painted (may be NULL) = 1 if anything repainted. PRISM_ERR_STATE
 * before the first layout. */
int32_t prism_tree_frame(PrismTree* t, uint8_t* out_painted);
/* Row `y` (< h, else PRISM_ERR_ARG) of the last rendered Surface as UTF-8: every cell's cluster in order,
 * continuation cells skipped, control bytes as '?', trailing blanks NOT trimmed (a default cell is a
 * space). Writes up to `cap` bytes into `buf`; *out_len = bytes NEEDED (computed independently of what
 * fit). PRISM_ERR_TOO_SMALL if cap < needed (buf then holds a truncated prefix). PRISM_ERR_NULL if `buf`
 * is NULL while `cap > 0`. PRISM_ERR_STATE before the first layout. */
int32_t prism_tree_row_text(PrismTree* t, uint16_t y, uint8_t* buf, size_t cap, size_t* out_len);
/* The Tab/Shift-Tab focus order (copied); also the order the run loop's FocusRing uses. Calling it again
 * unlights the previous ring first and resets focus to controls[0]. PRISM_ERR_STATE while prism_tree_run
 * is on the stack (the running loop and this call now share ONE ring — c-abi review 01M1SQ5S3P — so a
 * re-set is refused outright rather than silently re-pointing focus out from under a running loop). */
int32_t prism_tree_set_focus(PrismTree* t, PrismControl* const* controls, size_t n);
/* Route one keystroke (wire form above; a value it refuses is PRISM_ERR_ARG) through the FocusRing exactly
 * as the terminal loop would: Tab / Shift-Tab chords cycle (consumed = 0 on an EMPTY ring — nothing to move
 * focus to); every other keystroke goes to the focused control's on_keystroke. An arrow chord (Up/Down/Left/Right)
 * is offered to the focused control first and what its on_keystroke returns is the claim; an arrow it declines is still kept by a text control
 * (Left/Right, and Up/Down when multi-line: a caret at its edge stays in its field) and by a radio button, which
 * moves to and selects the previous/next radio of its group. An arrow never moves focus between controls
 * (Tab / Shift-Tab do): one nobody keeps is *out_consumed = 0, for the host to use. prism_tree_run's raw_arrows
 * is a run option (an arrow goes to the focused control alone) and this call has no such mode.
 * *out_consumed = 1 if something took it. */
int32_t prism_tree_key(PrismTree* t, uint32_t key, uint8_t* out_consumed);
/* The cap-gated semantic projection of `root` for a viewer holding `caps`, serialized through
 * SemanticWire into buf (byte 0 = PRISM_SEM_FLAG_* bits; at most PRISM_SEMANTIC_MAX_EVENTS events).
 * The tree's open overlay entries float after `root`, each behind a `layer` record in stack order, the
 * key-owning one marked (c-abi.md §10). Same buffer contract as prism_tree_row_text. */
int32_t prism_tree_semantic(PrismTree* t, PrismControl* root, const uint16_t* caps, size_t n,
                            uint8_t* buf, size_t cap, size_t* out_len);

/* ── the host-embed pixel seam (c-abi.md §9c, 01M1TT63N) ───────────────────────────────────────── *
 * The THIRD hosting mode. prism_tree_run's two modes each have prism own the OS surface AND the event
 * loop (a terminal; a USER32 window with an HWND per leaf). A WinForms/WPF/Avalonia host already owns
 * both and cannot call a blocking loop. The cell seam above has the right SHAPE for such a host --
 * host-driven, non-blocking, pull-based -- but its output is a TEXT grid. These four exports are that
 * seam in PIXELS: the host calls layout_px on resize and frame_px per paint, blits the buffer
 * prism_tree_pixels borrows into its own bitmap, and feeds its own mouse through prism_tree_pointer. */
/* Measure + arrange `root` (must belong to `t`) at w x h PIXELS and paint it into a tree-owned truecolor
 * surface through the native-widget dispatch (beveled/etched pixel widgets, NOT a cell render scaled up).
 * `theme` is an enum prism_theme value; an unknown one is PRISM_ERR_ARG. Re-callable; a different size
 * reallocates the pixel buffer AND forces a full relayout + repaint, exactly as prism_tree_layout does
 * for the cell seam. This is the call a host makes from its resize handler. */
int32_t prism_tree_layout_px(PrismTree* t, PrismControl* root, uint16_t w, uint16_t h, uint8_t theme);
/* One incremental frame over the last layout_px'd root -- the pixel twin of prism_tree_frame, and what a
 * host's paint/idle handler calls so a repaint is not a full relayout. *out_painted (may be NULL) = 1 if
 * anything repainted. PRISM_ERR_STATE before the first prism_tree_layout_px. */
int32_t prism_tree_frame_px(PrismTree* t, uint8_t* out_painted);
/* Borrow the painted RGBA buffer: *out_pixels is 0x00RRGGBB, *out_pitch pixels per row (== *out_w today;
 * a separate field because every host bitmap API takes a stride). The borrow is valid until the next
 * prism_tree_layout_px -- which may REALLOCATE -- or prism_tree_destroy; prism_tree_frame_px repaints in
 * place, so the pointer survives it and the CONTENT does not. Every out-parameter is required
 * (PRISM_ERR_NULL). PRISM_ERR_STATE before the first prism_tree_layout_px. */
int32_t prism_tree_pixels(PrismTree* t, const uint32_t** out_pixels, uint32_t* out_w, uint32_t* out_h,
                          uint32_t* out_pitch);
/* Route a pointer-down at (x, y) -- PIXEL coordinates in the same space layout_px laid the tree out in,
 * so a host passes its client-area mouse coordinate through unconverted. Overlay entries are consulted
 * top-down first (the order prism_tree_key routes keys in), then the main root; the hit's .invoke fires
 * cap-checked against `caps` through the SAME invokeAction an agent's verb uses, so a click never
 * bypasses a cap. *out_hit (required) = the control under the point whatever the invoke outcome, or NULL
 * if the point missed the tree -- a NULL hit with a non-empty overlay is the outside-click a host's own
 * dismiss policy reads (this export is the mechanism, never the policy). PRISM_ERR_STATE before the
 * first prism_tree_layout_px (nothing is arranged to hit-test). */
int32_t prism_tree_pointer(PrismTree* t, uint16_t x, uint16_t y, const uint16_t* caps, size_t n,
                           PrismControl** out_hit);

/* ── the pointer half that is not a click, and a caller's own theme (c-abi.md §9d, 01M2M8MQ7) ───── *
 * Both additive at PRISM_ABI_MINOR 2: an ABI-4.1 caller links and runs against this library unchanged. */
/* Route a pointer MOVE at (x, y) -- the same PIXEL space and the same forest as prism_tree_pointer
 * (overlay stack top-down, then the main root). The hit gains the `hovered` semantic state bit, the
 * control that had it loses it, and BOTH are marked visual-dirty, so the next prism_tree_frame_px
 * reports painted = 1 and repaints them.
 * *out_changed (may be NULL) = 1 iff the hovered control CHANGED. That flag, not a coalescing buffer,
 * is this seam's answer to a host that delivers moves at an arbitrary rate: the route is a hit-test walk
 * with no allocation and no invoke, and a move WITHIN one control re-dirties nothing -- so N moves over
 * one control cost ONE repaint, not N. Rate-limiting stays the host's: it owns the loop, its message
 * pump already coalesces, and prism cannot wake itself to flush a deferred move.
 * *out_hit (may be NULL) = the control under the point, or NULL on a miss (a tooltip / status-line host
 * wants it; a host that only repaints passes NULL).
 * It is a separate export from prism_tree_pointer, not an event-kind tag on it, because the two differ
 * in argument set and in ENFORCEMENT: a click is cap-checked through invokeAction and takes `caps`, a
 * move invokes nothing and must not be cap-gated. `caps` is therefore absent here by design.
 * The previous hover is kept ON THE TREE (a host has nowhere sensible to keep an opaque control identity
 * between two mouse messages); prism_tree_layout_px/_opts clears it, since a relayout moves every rect
 * and this seam holds no pointer position to re-resolve against.
 * PRISM_ERR_STATE before the first prism_tree_layout_px (nothing is arranged to hit-test). */
int32_t prism_tree_pointer_move(PrismTree* t, uint16_t x, uint16_t y, PrismControl** out_hit,
                                uint8_t* out_changed);
/* prism_tree_layout_px with a caller-supplied palette, box metrics, DPI and font instead of a bare
 * preset tag -- identical in every other respect, and prism_tree_layout_px is implemented AS this call
 * with a default-filled options value, so the two cannot drift. `opts` is required (PRISM_ERR_NULL).
 * PRISM_ERR_ARG for an unrecognized struct_size, an unknown flag bit, an unknown theme or font tag, or a
 * font_scale above PRISM_MAX_FONT_SCALE -- and NOTHING on the tree is written before every one of those
 * has passed, so a rejected call leaves a surface the host is already blitting exactly as it was. */
int32_t prism_tree_layout_px_opts(PrismTree* t, PrismControl* root, uint16_t w, uint16_t h,
                                  const PrismPixelOptions* opts);

/* ── overlay layer (01M1TT62Z) -- float a control subtree ABOVE the main tree, hit-tested first ──── *
 * One layer per tree; a fixed PRISM_MAX_OVERLAYS-deep stack of BORROWED control handles (never freed by
 * the layer). Composited over `surface` after every prism_tree_layout/prism_tree_frame repaint;
 * prism_tree_key routes to the topmost entry that has wired a generic on_keystroke (entries above it are
 * key-transparent). A host driving its OWN pointer source routes clicks either through
 * prism_tree_pointer (the host-embed pixel seam above, which consults this stack top-down first) or atop
 * hit_test/top/is_empty itself; the DISMISS policy is the host's in both cases -- the layer is a pure
 * mechanism, never the policy. */
/* Push `c` (must belong to `t`) onto the top of the stack at absolute rect (x, y, w, h) -- it becomes
 * the visually-topmost, first-hit-tested entry, and the key owner if it wires an on_keystroke. It floats from
 * the root it is projected with (gate it with prism_control_set_observe_cap -- c-abi.md §10).
 * PRISM_ERR_FULL beyond PRISM_MAX_OVERLAYS concurrently-open entries; PRISM_ERR_STATE if `c` is already an entry. */
int32_t       prism_tree_overlay_push(PrismTree* t, PrismControl* c, uint16_t x, uint16_t y, uint16_t w, uint16_t h);
/* Pop the topmost entry (close the most-recently-opened popup). PRISM_ERR_STATE if the stack is empty. */
int32_t       prism_tree_overlay_pop(PrismTree* t);
/* Is the overlay stack empty? */
int32_t       prism_tree_overlay_is_empty(PrismTree* t, uint8_t* out_v);
/* The topmost entry's handle (the visually-topmost popup), or NULL if the stack is empty. */
PrismControl* prism_tree_overlay_top(PrismTree* t);
/* Hit-test the overlay stack top-down at (x, y): the topmost entry covering the point wins; NULL if the
 * point misses every overlay (the caller then hit-tests the main tree itself, or, for a modal popup,
 * treats NULL as an outside-click). Requires a completed prism_tree_layout/prism_tree_frame. */
PrismControl* prism_tree_overlay_hit_test(PrismTree* t, uint16_t x, uint16_t y);

/* ── the pixel seam's keyboard, and Image pixels (c-abi.md §9e, 01M8QEP4D) ───────────────────────── *
 * Both additive at PRISM_ABI_MINOR 3: an ABI-4.2 caller links and runs against this library unchanged. */
/* Route one PHYSICAL key edge from the host's keyboard -- what prism_tree_key cannot carry: a key-UP, and
 * which key moved rather than what it typed. `key` is an enum prism_key, `action` an enum
 * prism_key_action, `mods` a bit set of PRISM_MOD_*; an unknown tag or an unknown mod bit is PRISM_ERR_ARG
 * and nothing is routed. *out_consumed (required) = 1 iff a recipient took the edge: the host then sends
 * NO translated key (prism_tree_key) for that press. An `up` never translates whatever it returns. The
 * pairing table guarantees every consumed down its up, so a consumer is never left holding a key. Tab and
 * Shift-Tab reach only a control that asked for Tab. PRISM_ERR_STATE before prism_tree_layout_px. */
int32_t prism_tree_key_edge(PrismTree* t, uint8_t key, uint8_t action, uint8_t mods, uint8_t* out_consumed);
/* Tell the seam whether the host's window has keyboard focus. focused = 0 releases every held key (a
 * synthetic up to each consumer) and the pointer: a host that lost focus never sees the matching ups.
 * PRISM_ERR_STATE before prism_tree_layout_px. */
int32_t prism_tree_host_focus(PrismTree* t, uint8_t focused);
/* ── the pixel seam's IME composition (c-abi.md §9j, 01M972P74) ─────────────────────────────────── *
 * Additive at PRISM_ABI_MINOR 1 (major 5): an ABI-5.0 caller links and runs against this library unchanged. A host
 * that does nothing keeps the platform's own composition window. */
/* PRISM_PREEDIT_NO_CURSOR: prism_tree_preedit's cursor_start for "no cursor" (the cursor sits at the composition's end). */
#define PRISM_PREEDIT_NO_CURSOR 0xFFFFFFFFu
/* Hand the focused text control the composition (preedit) the host's IME has in progress: UTF-8, `len` bytes. It is
 * DRAWN by the focused text control at its caret, underlined, and is never in any text getter (prism_textinput_get_text
 * and friends). cursor_start/cursor_end are a byte range into the text (a caret when equal, else the clause being
 * converted); PRISM_PREEDIT_NO_CURSOR in cursor_start means none, start > end is PRISM_ERR_ARG. len = 0 clears it;
 * invalid UTF-8 also clears it (not an error). A NULL ptr with len > 0 is PRISM_ERR_NULL. *out_taken (may be NULL) = 1
 * iff a focused control drew it. The host sends an EMPTY preedit when its composition ends or is cancelled, BEFORE it
 * commits the text through prism_tree_key. PRISM_ERR_STATE before prism_tree_layout_px. */
int32_t prism_tree_preedit(PrismTree* t, const uint8_t* ptr, size_t len, uint32_t cursor_start, uint32_t cursor_end, uint8_t* out_taken);
/* The focused text control's caret rect in surface pixels (where the composition's cursor is, after the preedit). Call
 * it after each frame while a text control is focused and place the IME window there. *out_active = 1 with the rect
 * when a text control is focused, else 0 and the rect zeroed. Every out-pointer may be NULL.
 * PRISM_ERR_STATE before prism_tree_layout_px. */
int32_t prism_tree_text_anchor(PrismTree* t, int32_t* out_x, int32_t* out_y, uint32_t* out_w, uint32_t* out_h, uint8_t* out_active);
/* 1 once after prism committed a composition itself on an internal focus move (the host's IME still holds it), then 0:
 * tell the IME to discard it (ImmNotifyIME(CPS_CANCEL), or the platform's equivalent). 0 for a NULL tree. */
uint8_t prism_tree_take_composition_cancel(PrismTree* t);
/* ── the pixel seam's system colours (c-abi.md §9l, Y2) ──────────────────────────────────────────── *
 * Additive at PRISM_ABI_MINOR 3 (major 5): an ABI-5.2 caller links and runs unchanged. */
#define PRISM_SYSTEM_COLORS_DARK          0x01u  /* the host's scheme is dark */
#define PRISM_SYSTEM_COLORS_HIGH_CONTRAST 0x02u  /* the host is in a forced-colours / high-contrast mode */
/* Report the host's own colours: `colors` points at 8 uint32_t, 0x00RRGGBB, in the order bg, fg, accent, danger, hover,
 * border, bevel_light, bevel_dark (the same order as PrismPixelOptions.colors). They are what PRISM_THEME_SYSTEM and every
 * PRISM_COLOR_SYS_* cell colour paint in on the pixel seam (until a host reports, the built-in classic light set); a tree
 * on a fixed theme with no sys_* colour repaints the same pixels. Valid before the first prism_tree_layout_px (the session
 * it creates takes them) and at any time after, from any callback but a row-style one (PRISM_ERR_STATE): the surface repaints on the next frame, with no layout
 * pass. Call it again whenever the host's colours change (OS theme, high contrast, light and dark). NULL colours is
 * PRISM_ERR_NULL; an unknown flags bit is PRISM_ERR_ARG and nothing changes. */
int32_t prism_tree_set_system_colors(PrismTree* t, const uint32_t* colors, uint8_t flags);
/* Show a host-owned w x h pixel buffer in an Image: `pixels` points at `len` uint32_t, row-major
 * 0x00RRGGBB. The buffer is BORROWED, not copied: it must stay valid and unmoved until the next
 * prism_image_set_pixels / prism_image_clear_pixels on this image or prism_tree_destroy. Calling this
 * again with the same pointer repaints it (an in-place rewrite alone does not). PRISM_ERR_KIND for a
 * non-Image; PRISM_ERR_NULL for NULL `pixels`; PRISM_ERR_ARG for w or h zero, w * h > len, or a pointer
 * not 4-byte aligned -- the previous source is left in place. */
int32_t prism_image_set_pixels(PrismControl* img, const uint32_t* pixels, size_t len, uint16_t w, uint16_t h);
/* Drop an Image's pixel source (it returns to its placeholder; the host buffer is no longer referenced). */
int32_t prism_image_clear_pixels(PrismControl* img);

/* ── the run loop ──────────────────────────────────────────────────────────────────────────────── */
/* Zero the struct, then set struct_size = sizeof(PrismRunOptions). The library rejects an unknown
 * struct_size with PRISM_ERR_ARG (this is how fields are added without an ABI break). Layout on x86-64
 * (Linux and Windows alike): struct_size@0 mode@4 width@6 height@8 raw_arrows@10 quit_keys_ptr@16
 * quit_keys_len@24 title_ptr@32 title_len@40 on_tick@48 tick_user@56, sizeof 64. */
typedef struct PrismRunOptions {
    uint32_t        struct_size;  /* = sizeof(PrismRunOptions) */
    uint8_t         mode;         /* enum prism_run_mode; TERMINAL, NATIVE (Windows), WINDOW (a desktop-host build); SEMANTIC and any mode this library lacks are PRISM_ERR_UNSUPPORTED */
    uint8_t         _pad0;
    uint16_t        width;        /* non-terminal modes: the cell grid / initial window size */
    uint16_t        height;
    uint8_t         raw_arrows;   /* terminal: 1 = arrows go to the focused control's on_keystroke alone (no text-caret or radio-group rule); no arrow moves focus either way */
    uint8_t         _pad1[5];
    const uint8_t*  quit_keys_ptr;/* terminal: raw bytes that quit the loop. NULL ⇒ { 0x03 } (Ctrl-C); non-NULL with
                                     quit_keys_len == 0 is a DELIBERATE empty set (Escape-only — the caller opted out
                                     of the Ctrl-C/`q` default), distinct from NULL. A lone Escape quits in every mode
                                     unless the focused control claims it. */
    size_t          quit_keys_len;
    const uint8_t*  title_ptr;    /* native and window mode: the window title */
    size_t          title_len;
    prism_tick_fn   on_tick;      /* per-iteration hook (may be NULL); fires on the run thread */
    void*           tick_user;
} PrismRunOptions;
/* Blocks until the program quits (terminal: a quit key / unclaimed Esc / prism_tree_request_quit; native:
 * window closed / prism_tree_request_quit; window: the same, a pixel window over the cell grid, width x height
 * cells at the face's cell size). Uses the focus order from prism_tree_set_focus. PRISM_ERR_STATE
 * if re-entered while running. PRISM_ERR_UNSUPPORTED for a recognized-but-unavailable mode (native on a
 * non-Windows build; window in a library built without the desktop host). */
int32_t prism_tree_run(PrismTree* t, PrismControl* root, const PrismRunOptions* opts);
/* Ask a running loop to end after the current iteration (terminal: a flag the loop checks each pass;
 * native: Window.close). Callable from a callback. PRISM_ERR_STATE if not running. */
int32_t prism_tree_request_quit(PrismTree* t);

/* Put UTF-8 text on the OS clipboard of the host running the loop: Windows CF_UNICODETEXT (native), OSC 52
 * (terminal), navigator.clipboard (browser). Process-wide, no tree handle; call it from a callback on the thread
 * that entered prism_tree_run. PRISM_ERR_UNSUPPORTED: no running host has a clipboard (not running, a headless
 * seam, a pixel host); PRISM_ERR_ARG: not valid UTF-8; PRISM_ERR_IO: the host has one and the write failed;
 * PRISM_ERR_NULL: text NULL with len > 0. A terminal that ignores OSC 52 still answers PRISM_OK. */
int32_t prism_clipboard_set_text(const uint8_t* text, size_t len);
/* prism_clipboard_set_text that also says what the PRISM_OK meant (additive at PRISM_ABI_MINOR 11). If out_sent is
 * not NULL, *out_sent is 1 when the host emitted a request nothing can confirm (a terminal's OSC 52, the browser's
 * async write: word the status "sent to the clipboard"), and 0 when a native clipboard confirmed the write (Windows
 * CF_UNICODETEXT: "copied") or the call did not succeed. Same statuses and argument checks as the call above. */
int32_t prism_clipboard_set_text_ex(const uint8_t* text, size_t len, uint8_t* out_sent);

/* ── the pointer stream over the pixel seam (c-abi.md §9d, 01M8QSBE5) ────────────────────────────── *
 * Additive at PRISM_ABI_MINOR 4: an ABI-4.3 caller links and runs against this library unchanged. */
/* One event of the host's pointer DEVICE, for a host that owns a mouse with buttons and a wheel and would
 * otherwise send only a finished click (prism_tree_pointer) and a hover (prism_tree_pointer_move). `kind`
 * is an enum prism_pointer_kind, `button` an enum prism_pointer_button (the one a down or up is for),
 * `buttons` the PRISM_BUTTONS_* mask the host says is held AFTER the event, `mods` a bit set of
 * PRISM_MOD_*. x, y are signed PIXELS in the prism_tree_layout_px space and may be negative or past the
 * surface while a control holds capture (clamped to a 24-bit magnitude). A move or down whose mask lacks a
 * button the router still holds is the up the host missed (released outside the window): it is delivered
 * first as a recovered up that ends the gesture and completes no click. An unknown kind or button, or an
 * unknown buttons/mods bit, is PRISM_ERR_ARG and nothing is routed. `caps` gate what a click or a drag
 * does, as in prism_tree_pointer. *out_flags (required) = PRISM_POINTER_* bits (hit, hover_changed,
 * consumed -- suppress the platform default, captured -- hold platform capture); *out_hit (may be NULL) =
 * the control under the pointer, or the one a completed click landed on, or NULL. Within one gesture a
 * host uses this stream OR the prism_tree_pointer / prism_tree_pointer_move pair, not both.
 * PRISM_ERR_STATE before prism_tree_layout_px. */
int32_t prism_tree_pointer_event(PrismTree* t, uint8_t kind, int32_t x, int32_t y, uint8_t button,
                                 uint8_t buttons, uint8_t mods, const uint16_t* caps, size_t n,
                                 uint32_t* out_flags, PrismControl** out_hit);
/* One wheel event at (x, y). `unit` is an enum prism_wheel_unit; line and page deltas are in 120ths of a
 * unit (a notch of three lines is dy = 360), pixel deltas are surface pixels. Positive dy moves toward
 * later content, positive dx right. The wheel is offered from the control under the point outward until
 * one moves; *out_consumed (required) = 1 iff one did (suppress the host's own scroll), 0 at every
 * scroller's limit so the host's page scrolls. An unknown unit or mods bit is PRISM_ERR_ARG and delivers
 * nothing. PRISM_ERR_STATE before prism_tree_layout_px. */
int32_t prism_tree_pointer_wheel(PrismTree* t, int32_t x, int32_t y, int32_t dx, int32_t dy, uint8_t unit,
                                 uint8_t mods, uint8_t* out_consumed);
/* Release everything the pointer and keyboard owe the controls that were told of them: a synthetic up to
 * a control holding capture, a leave to the hover, a synthetic key up to each held key. Call it before
 * rebuilding controls in place (an arena reset returns the same addresses for different controls) and
 * when the window loses a capture it never reported. Idempotent. PRISM_ERR_STATE before
 * prism_tree_layout_px. */
int32_t prism_tree_release_input(PrismTree* t);
/* ABI minor 8: whether the router makes the context request from the secondary button. `on` nonzero (the
 * default) turns an unconsumed secondary press released over what it hit into one request, for a host that
 * forwards only the buttons; 0 makes none, for a host that sends its toolkit's own context gesture (a
 * WM_CONTEXTMENU, a DOM contextmenu) as PRISM_POINTER_KIND_CONTEXT and still forwards the secondary button, so
 * one gesture is one request. A tree setting: it holds across every later prism_tree_layout_px and may be set
 * before the first. PRISM_ERR_NULL for a NULL tree. */
int32_t prism_tree_set_context_synthesis(PrismTree* t, uint8_t on);

#ifdef __cplusplus
}
#endif
#endif /* PRISM_C_H */
