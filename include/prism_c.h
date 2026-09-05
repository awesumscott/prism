/* prism_c.h — the C ABI of the prism UI toolkit (annex/prism/src/cabi/). Design: docs/c-abi.md.
 *
 * SLICE 1 — HAND-WRITTEN CONTRACT. Both the Zig implementation (src/cabi/cabi.zig) and the C# bindings
 * (bindings/csharp/Prism/) conform to THIS file. Once the generator lands (c-abi.md §12) this header is
 * a regenerated artifact; until then, a change here is a change to both sides.
 *
 * Conventions (c-abi.md §2-§8):
 *   - Every handle is owned by its tree and freed ONLY by prism_tree_destroy. No per-control free.
 *   - Strings are (const uint8_t* ptr, size_t len) UTF-8, NOT NUL-terminated. Inputs are copied by the
 *     library; outputs are borrowed and valid until the next mutation of the same owner.
 *   - bool crosses as uint8_t (0/1). Enums cross as the stable tags below.
 *   - Every function returns int32_t status (PRISM_OK or a negative PRISM_ERR_*) or a handle that is
 *     NULL on failure. Nothing panics or unwinds across the boundary.
 *   - Single-threaded: every call on a tree happens on the thread that created it.
 *   - Callbacks receive the control they were registered on and that control's `user` pointer.
 */
#ifndef PRISM_C_H
#define PRISM_C_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* ── status codes ──────────────────────────────────────────────────────────────────────────────── */
#define PRISM_OK                 0
#define PRISM_ERR_NULL          -1   /* a required pointer argument was NULL */
#define PRISM_ERR_KIND          -2   /* the handle is not the control kind this function expects */
#define PRISM_ERR_OOM           -3   /* allocation failed */
#define PRISM_ERR_ARG           -4   /* an argument was out of range (bad enum tag, over-cap id, w/h 0) */
#define PRISM_ERR_FULL          -5   /* a fixed-capacity slot set is full (MAX_ACTIONS reached) */
#define PRISM_ERR_STATE         -6   /* call out of order (row_text before layout, run re-entered) */
#define PRISM_ERR_UNSUPPORTED   -7   /* the run mode is not available on this target / not built yet */
#define PRISM_ERR_DENIED        -8   /* invoke: the caps presented do not satisfy the action's cap */
#define PRISM_ERR_NOT_FOUND     -9   /* invoke: the control offers no action with that verb */
#define PRISM_ERR_TOO_SMALL    -10   /* an output buffer was too small; *out_len holds the needed size */
#define PRISM_ERR_IO           -11   /* a backend I/O failure (terminal raw mode, window open) */

/* ── stable tags (match prism's wire numbering: wire_sink.zig verbId = @intFromEnum(Verb)) ─────── */
enum prism_verb { PRISM_VERB_INVOKE = 0, PRISM_VERB_TOGGLE = 1, PRISM_VERB_SET_VALUE = 2,
                  PRISM_VERB_FOCUS = 3, PRISM_VERB_SCROLL = 4, PRISM_VERB_TEXT = 5 };
enum prism_role { PRISM_ROLE_GROUP = 0, PRISM_ROLE_REGION = 1, PRISM_ROLE_LABEL = 2, PRISM_ROLE_BUTTON = 3,
                  PRISM_ROLE_FIELD = 4, PRISM_ROLE_TOGGLE = 5, PRISM_ROLE_LIST = 6, PRISM_ROLE_LISTITEM = 7,
                  PRISM_ROLE_MENUITEM = 8 };
enum prism_orientation { PRISM_ORIENT_VERTICAL = 0, PRISM_ORIENT_HORIZONTAL = 1 };
enum prism_run_mode { PRISM_MODE_TERMINAL = 0, PRISM_MODE_WINDOW = 1, PRISM_MODE_NATIVE = 2,
                      PRISM_MODE_SEMANTIC = 3 };
/* Key codes for prism_tree_key: a Unicode scalar, or one of prism's routing sentinels
 * (backends/enix_term.zig `Key`). Tab = 0x09, Enter = 0x0D, Space = 0x20, Esc = 0x1B. */
#define PRISM_KEY_UP    0xF002u
#define PRISM_KEY_DOWN  0xF003u
#define PRISM_KEY_LEFT  0xF004u
#define PRISM_KEY_RIGHT 0xF005u
#define PRISM_KEY_PGUP  0xF00Cu
#define PRISM_KEY_PGDN  0xF00Du

#define PRISM_CAP_PUBLIC 0u          /* core.PUBLIC — no cap required */
#define PRISM_MAX_ACTIONS 4          /* per-control action slots (c-abi.md §4) */

/* ── opaque handles ─────────────────────────────────────────────────────────────────────────────── */
typedef struct PrismTree PrismTree;        /* owns every node/signal below; the arena + the headless Surface */
typedef struct PrismControl PrismControl;  /* a C-layer Node record (kind + user + actions + the control body) */
typedef struct PrismSignal PrismSignal;    /* a tree-owned Signal of one of the four kinds */

/* ── callbacks ─────────────────────────────────────────────────────────────────────────────────── */
typedef void (*prism_action_fn)(PrismControl* control, void* user);
typedef void (*prism_bool_fn)(PrismControl* control, uint8_t value, void* user);
typedef void (*prism_tick_fn)(void* user);

/* ── tree lifecycle ─────────────────────────────────────────────────────────────────────────────── */
PrismTree* prism_tree_new(void);
void       prism_tree_destroy(PrismTree* tree);   /* frees every control, signal, and buffer it owns */
/* ABI version the library was built with; the C# side checks it at load. Bumped on any incompatible
 * change to this header. */
uint32_t   prism_abi_version(void);
#define PRISM_ABI_VERSION 1u

/* ── generic control surface (any kind) ────────────────────────────────────────────────────────── */
int32_t prism_control_set_user(PrismControl* c, void* user);
int32_t prism_control_get_user(PrismControl* c, void** out_user);
/* Semantic face: role, name (static label), automation id (<= ID_MAX = 16 bytes, required on any
 * action-bearing node the semantic wire is to advertise), observe cap + tombstone. */
int32_t prism_control_set_role(PrismControl* c, uint8_t role);
int32_t prism_control_set_name(PrismControl* c, const uint8_t* ptr, size_t len);
int32_t prism_control_set_id(PrismControl* c, const uint8_t* ptr, size_t len);
int32_t prism_control_set_observe_cap(PrismControl* c, uint16_t cap, uint8_t tombstone);
/* Register an action: verb tag + gating cap + the C callback (receives control + user). Up to
 * PRISM_MAX_ACTIONS per control; PRISM_ERR_FULL beyond. Re-registering an existing verb replaces it. */
int32_t prism_control_add_action(PrismControl* c, uint8_t verb, uint16_t cap, prism_action_fn fn);
/* Drive a verb the way an agent would: cap-checked through invokeAction (PRISM_ERR_DENIED /
 * PRISM_ERR_NOT_FOUND). `caps` is the presented cap-set (may be NULL with n = 0 = PUBLIC only). */
int32_t prism_control_invoke(PrismControl* c, uint8_t verb, const uint16_t* caps, size_t n);
/* Arranged rect after the last layout (cells). */
int32_t prism_control_rect(PrismControl* c, uint16_t* x, uint16_t* y, uint16_t* w, uint16_t* h);

/* ── controls (slice 1) — constructors return NULL on OOM/ARG ───────────────────────────────────── */
PrismControl* prism_textblock_new(PrismTree* t, const uint8_t* ptr, size_t len);
int32_t       prism_textblock_set_text(PrismControl* c, const uint8_t* ptr, size_t len);
int32_t       prism_textblock_get_text(PrismControl* c, const uint8_t** out_ptr, size_t* out_len);
int32_t       prism_textblock_bind_text(PrismControl* c, PrismSignal* str_sig);   /* PRISM_ERR_KIND if not a str signal */
int32_t       prism_textblock_unbind(PrismControl* c);

PrismControl* prism_button_new(PrismTree* t, const uint8_t* ptr, size_t len);
/* Convenience: register PRISM_VERB_INVOKE with PRISM_CAP_PUBLIC (== prism_control_add_action). */
int32_t       prism_button_on_click(PrismControl* c, prism_action_fn fn);

PrismControl* prism_checkbox_new(PrismTree* t, const uint8_t* ptr, size_t len, uint8_t checked);
int32_t       prism_checkbox_set(PrismControl* c, uint8_t checked);      /* fires on_change if it changed */
int32_t       prism_checkbox_get(PrismControl* c, uint8_t* out_checked);
int32_t       prism_checkbox_on_change(PrismControl* c, prism_bool_fn fn);

/* Children are copied into the tree's arena at construction (a retained tree; no add/remove). A child
 * may appear under exactly one parent; every child must belong to the same tree. */
PrismControl* prism_stackpanel_new(PrismTree* t, uint8_t orientation, PrismControl* const* children, size_t n);
PrismControl* prism_border_new(PrismTree* t, PrismControl* child);

/* ── signals (fixed instantiation set: str / bool / i32 / f32) ──────────────────────────────────── */
PrismSignal* prism_signal_str_new(PrismTree* t, const uint8_t* ptr, size_t len);
int32_t      prism_signal_str_set(PrismSignal* s, const uint8_t* ptr, size_t len);   /* copies; no-op write is silent */
int32_t      prism_signal_str_get(PrismSignal* s, const uint8_t** out_ptr, size_t* out_len);
PrismSignal* prism_signal_bool_new(PrismTree* t, uint8_t v);
int32_t      prism_signal_bool_set(PrismSignal* s, uint8_t v);
int32_t      prism_signal_bool_get(PrismSignal* s, uint8_t* out_v);
PrismSignal* prism_signal_i32_new(PrismTree* t, int32_t v);
int32_t      prism_signal_i32_set(PrismSignal* s, int32_t v);
int32_t      prism_signal_i32_get(PrismSignal* s, int32_t* out_v);
PrismSignal* prism_signal_f32_new(PrismTree* t, float v);
int32_t      prism_signal_f32_set(PrismSignal* s, float v);
int32_t      prism_signal_f32_get(PrismSignal* s, float* out_v);

/* ── the headless seam (c-abi.md §9) ───────────────────────────────────────────────────────────── */
/* Measure + arrange `root` into a tree-owned cell Surface of w×h (cell layout metrics, default theme)
 * and render it. Re-callable; a different size reallocates the Surface. */
int32_t prism_tree_layout(PrismTree* t, PrismControl* root, uint16_t w, uint16_t h);
/* Re-render the last laid-out root into the Surface WITHOUT re-measuring (after a signal set / key /
 * invoke changed something). prism_tree_layout implies this. Runs the dirty passes only. */
int32_t prism_tree_frame(PrismTree* t);
/* Row `y` of the last rendered Surface as UTF-8 (continuation cells skipped, control bytes as '?').
 * Writes up to `cap` bytes into `buf`; *out_len = bytes needed. PRISM_ERR_TOO_SMALL if cap < needed
 * (buf then holds a truncated prefix). PRISM_ERR_STATE before the first layout. */
int32_t prism_tree_row_text(PrismTree* t, uint16_t y, uint8_t* buf, size_t cap, size_t* out_len);
/* The Tab/arrow focus order (copied). Also the order the run loop's FocusRing uses. */
int32_t prism_tree_set_focus(PrismTree* t, PrismControl* const* controls, size_t n);
/* Route one key through the FocusRing exactly as the terminal loop would (Tab cycles; the rest go to
 * the focused control's on_key). *out_consumed = 1 if something took it. */
int32_t prism_tree_key(PrismTree* t, uint32_t key, uint8_t* out_consumed);
/* The cap-gated semantic projection of `root` for a viewer holding `caps`, serialized through
 * SemanticWire into buf. Same buffer contract as prism_tree_row_text. */
int32_t prism_tree_semantic(PrismTree* t, PrismControl* root, const uint16_t* caps, size_t n,
                            uint8_t* buf, size_t cap, size_t* out_len);

/* ── the run loop ──────────────────────────────────────────────────────────────────────────────── */
typedef struct PrismRunOptions {
    uint8_t         mode;         /* enum prism_run_mode; TERMINAL + NATIVE in slice 1, others PRISM_ERR_UNSUPPORTED */
    uint16_t        width;        /* non-terminal modes: the cell grid / initial window size */
    uint16_t        height;
    const uint8_t*  title_ptr;    /* native mode window title */
    size_t          title_len;
    prism_tick_fn   on_tick;      /* per-iteration hook (may be NULL) */
    void*           tick_user;
} PrismRunOptions;
/* Blocks until the program quits (terminal: quit key / Esc unclaimed; native: window closed). Uses the
 * focus order from prism_tree_set_focus. PRISM_ERR_STATE if re-entered while running. */
int32_t prism_tree_run(PrismTree* t, PrismControl* root, const PrismRunOptions* opts);

#ifdef __cplusplus
}
#endif
#endif /* PRISM_C_H */
