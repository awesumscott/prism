# prism C ABI + C# bindings — authoring prism programs from another language

`[active]` — promotion trigger met 2026-09-05: the same slice-1 C# sample runs headless under xunit on
Linux, over a real Linux pty, and in native USER32 mode on Windows (`prism_c.dll` via WSL interop);
evidence in `CHANGELOG.md`. Windows *console* mode is unexercised (no console over bare WSL interop;
tracked). Companion to `rendering-projections.md` (the projections the ABI drives) and
Enix's `semantic-ui.md` (the semantic face the ABI must carry across). The
contract itself is `../include/prism_c.h`; this doc is the *why* of its shape.

## Problem

prism is a Zig library. Its authoring model — a retained `Control` tree, explicit-deps `Signal`s,
cap-gated verb actions, one tree → four projections — is the product; Zig is the implementation
language. A programmer in C# (or any language that can call C) cannot write a prism program today
because nothing in the library is reachable from outside Zig: there is no `export fn` anywhere in
`prism`. The ask is a **C# library for writing prism applications**, over a **shared library
built from the Zig tree**. The same C surface serves any other binding later; C# is the first consumer,
so the shape is built for it (Enix's `known-shape-first.md`).

## Forces

- **prism's core is allocator-free, freestanding-safe, and borrows every slice.** A `TextBlock.init`
  keeps the caller's `[]const u8`; a `StackPanel.init` keeps the caller's children slice; a `Button`
  keeps its `[]const Action`. Stable node addresses are a *requirement* of the model (controls point
  at each other). A foreign caller has none of those guarantees: its strings are GC-managed, its arrays
  are movable, its objects die when it forgets them.
- **The callback shape is already C-shaped.** `Action.handler` is `*const fn (*Control, ?*anyopaque)
  void` with a per-control opaque `ctx`; `Checkbox.on_change` and `on_tick` follow the same pattern.
  Nothing here needs closures or a trampoline library.
- **Generics.** `Signal(T)` monomorphizes per `T`, and every control's `bindX` names its `T`. A C ABI
  cannot be generic; it exposes a fixed instantiation set.
- **Concrete-type access is `@fieldParentPtr` from the embedded `Control`.** A wrong-typed pointer is
  silent UB. Across a language boundary, wrong-typed handles are a *when*, not an *if*.
- **The run loops live in the backend layer** and the projections are comptime-gated by target
  (`run_app.zig`). A hosted shared library has every hosted projection available: terminal on every
  OS, native USER32 on Windows, the headless pixel/cell renders everywhere.
- **The test seam must run without a TTY or a desktop.** The annex gate is `zig build test` + the
  `x86_64-windows-gnu` cross-build; a C# test suite must be equally headless.

## The chosen shape

### 1. A backend-layer module, never a core change

`src/cabi/` is a peer of `backends/` — it imports `prism`, `prism_terminal`, `prism_app` (and
`prism_win32` on Windows) and is imported by nothing. The core keeps its freestanding guarantee
exactly as `run_app.zig`'s doc comment argues for `runApp`. Built two ways from one source: a shared
library artifact (`libprism_c.so` / `prism_c.dll`, the `cabi` install step) and the ordinary
`zig build test` host-unit tests, which call the `export fn`s directly as Zig functions. The Windows
build links `user32`/`gdi32`/`comctl32`, the same set the win32 examples link.

`prism_c.dll` embeds **no** manifest, deliberately (01M8SGNB3). Windows reads the comctl32-v6 manifest as RT_MANIFEST
id 1 of the *process's executable* to build the process default activation context; a DLL's id-1 resource is only a
dependency declaration for the loader, and its id-2 resource applies only under an isolation-aware activation that
prism does not set up, so an embedded copy never made `prism_c.dll`'s windows use v6 (it had been shipped as if it did).
A C ABI host (a C# exe, say) must carry its own v6 + PMv2 manifest for themed controls and a floating combo list;
prism's `examples/win32.manifest` is a ready template. A host that does not still gets working combos, because each
combo HWND is sized to field + dropped list on every comctl32 version (`win32_combo.zig`); PMv2 is entered per-thread
by the library regardless (`enterPerMonitorV2`).

**One refactor in the backend layer earns its place:** `runApp(buildTree, opts)` becomes
`buildTree` + a new `pub fn runRoot(alloc, root, opts)`, and the C layer calls `runRoot` with an
already-built root. The alternative — smuggling a prebuilt root through `buildTree`'s
`fn(Allocator) !*Control` shape via a global — is exactly the hidden-state the capability-passed
`main` was adopted to remove.

### 2. Handles are C-layer node records, not raw `*Control`

Every control the C layer creates lives in a **`Node`** record: `{ user: ?*anyopaque,
actions: [MAX_ACTIONS]Action, cbs: [MAX_ACTIONS]?ActionFn, extra: Extra, body: union(Kind) { … } }`. The public
`PrismControl*` is a pointer to the `Node`. Every typed export (`prism_textblock_set_text`) opens with
`node.bodyOf(.textblock) orelse return PRISM_ERR_KIND`, which returns the body AS that kind or null;
the untyped tree exports reach the embedded `Control` through the union. This turns the worst
foreign-caller failure — a wrong-typed handle — from silent UB into a status code, at the cost of one
tag compare per call. Raw `*Control` never crosses the boundary.

A node's **kind is derived, never stored**: `node.kind()` is `std.meta.activeTag(node.body)`, so there is no
second record of it to drift from the body (a `Node` has no `kind` field). State that only some kinds carry lives
in `node.extra` (`cabi.Extra`, a tagged union: `.repl` holds the eval out-buffer, the §4a candidates sink and the
owned popup; `.contextmenu` the cascade children and the cascade-child flag; `.repl_popup` marks a Repl's
popup; `.none` for the rest), so no other kind pays for it and no trampoline unwraps an optional. `Node.deinit`
is generated from the table: it frees the node's general-allocator buffers and its `extra`, and calls every body
`deinit()` that takes only `self` (ScrollViewer, TreeView, TableView), so `Tree.deinit` keeps no hand list.
Every callback trampoline fires through one `cabi.fire`, which owns the `in_callback` bracket.

`bodyOf` makes the kind check AND the narrowing **one act**, which is not a stylistic preference: the
earlier form tested a PARALLEL `kind` field (now derived from `body`, above) and then read `node.body.<k>`, and that guard proves
nothing to the compiler about the union's active tag. Every such read is an unproven tagged-union field
access, which a Debug build lowers to a safety check that copies the WHOLE union to read one tag byte —
N accesses, N copies, scaling with the largest control in the union rather than with the one in hand
(01M2F31M8; the 56-arm instance in `Node.control` reached a 1.68 MB stack frame and blew .NET's main
thread, 01M2EYVG6). Switching on `body` itself makes the tag the switch's own premise.

Handles are **owned by their tree and freed only by `prism_tree_destroy`**. There is no per-control
free: the retained model has no use for one (a rebuilt subtree is a `Mount` swap, a later slice), and a
free-while-referenced API is the second-worst foreign-caller failure. The tree holds an
`ArenaAllocator` for nodes and copied arrays (stable addresses, never individually freed) and a
general allocator for mutable string buffers (below).

### 3. Strings cross as `(ptr, len)` UTF-8 and are copied in

Never NUL-terminated: C# hands over exact-length UTF-8, a `strlen` is a bug waiting on an embedded
NUL, and prism's own text is `[]const u8`. **In:** the C layer copies into storage it owns.
Construction-time text (a label) goes into the arena. **Mutable text** (`set_text`, a string signal's
value) lives in a per-owner growable buffer on the tree's general allocator, replaced in place on set
— the arena would leak a copy per set. **Out** (`get_text`): a borrowed `(ptr, len)` valid only until the
next non-`get` call on the same tree — not "the same owner": a bound `TextBlock` reads *through* its
signal, so a `Signal.set` anywhere may move the bytes a `get_text` just returned. Input and output
buffers may alias (`set_text(c, get_text(c))`): the library stages the copy before touching the owner's
buffer. The C# wrapper copies to a managed string immediately.

### 3a. A tree crosses as one flat pre-order, depth-tagged array

A recursive structure (TreeView's `[]TreeNode`, ContextMenu's `Item.sub_items`) crosses as ONE contiguous
descriptor array in pre-order, each row carrying a `uint8_t depth`, and the library rebuilds the recursive
shape in its arena. It is the only encoding a recursive descriptor uses here; the native `.tree` widget
projection's `core.TreeNodeDesc` is a pre-order depth list too.

- **One validation rule:** `rows[0].depth == 0` and `rows[i].depth <= rows[i-1].depth + 1`, else the
  constructor is `PRISM_ERR_ARG`. Branch-ness is never sent — a row is a branch iff the next row is deeper
  — and a row kind that cannot have children (a menu separator) followed by a deeper row is
  `PRISM_ERR_ARG`. Under this rule every accepted array is a well-formed pre-order by construction.
- **A row's pre-order position is its identity at the boundary** — the index every per-item callback
  reports, at any depth. The caller flattened the array, so it maps an index back to its own model; the
  library exposes no paths or parent pointers.
- **Why one array:** C# pins it with one `fixed` (plus §12's per-string `DescMarshal` pins), and the C#
  side flattens its own recursive record with a depth counter (`TreeView.Flatten`). A pointer per level would
  need a pin handle per sub-array and admits cycles and shared sub-arrays the library would have to
  detect; a parent index instead of a depth would need its own "parent precedes child" and sibling-order
  checks to say what the +1 rule says in one comparison.

TreeView and ContextMenu run the one check, `cabi.checkDepthSeq`, so neither can drift laxer than the
rule (TreeView's own earlier parse accepted a nonzero first-row depth and a level jump, `01M28K41M`).

### 4. One `user` pointer per control; callbacks are plain C function pointers

`prism_control_set_user(c, void*)` stores the caller's pointer on the `Node`; every callback
registered on that control receives `(PrismControl*, user)`. Multiple actions on one control share the
one `user` (the C# wrapper is the `user` — a `GCHandle` to the managed control object — and dispatches
per verb inside). prism's `Control.ctx` points at the `Node`, so the Zig-side trampoline installed as
`Action.handler` finds the `Node`, then the C callback and `user`. Callback types are exactly the ones
prism already has: `action_fn(control, user)`, `bool_fn(control, uint8_t, user)`, `tick_fn(user)`, plus
`u32_fn`/`f32_fn`/`u8u8_fn`/`u8enum_fn` for the class-A on_change shapes and `str_fn(control, const
uint8_t* ptr, size_t len, user)` (01M1ST0DP) for a str-VALUED hook (TextInput's on_change/on_submit,
Console's on_submit) — the same never-NUL-terminated `(ptr, len)` convention every string crosses the
boundary with (§3); `ptr` is NULL when `len == 0`.
`MAX_ACTIONS` per control is a fixed small number (4); a control needing more is a design smell prism
does not have.

Three more shapes landed in 01M1SZMYSK (ABI minor 5), for controls whose interactive unit is an ITEM
rather than the whole control, or whose hook returns data — neither fits the shapes above:
`index_fn(control, uint32_t index, user)` — a Breadcrumb segment or ContextMenu entry firing, one
callback registered per CONTROL, the index says which item; `index_str_fn(control, uint32_t index, const
uint8_t* ptr, size_t len, user)` — the same, plus a str payload keyed by that index (PropertyGrid's
`on_commit(row, new_value)`); `eval_fn(control, const uint8_t* in, size_t in_len, uint8_t* out, size_t
out_cap, size_t* out_len, user) -> uint8_t` — Repl's `on_eval`, the shape for a callback that returns ONE
string (a variable NUMBER of strings is §4a's sink): the caller writes its result into the tree-owned
`out`/`out_cap` scratch buffer the trampoline supplies (never allocating across the boundary, per §2),
reports the bytes written, and returns 1 if it produced output or 0 for none — the same "needed vs fit"
split `prism_tree_row_text` already uses, not a new convention.

**Managed exceptions never cross.** The C# `[UnmanagedCallersOnly]` trampolines catch everything,
park the exception on the owning tree, and the managed `Run`/`SendKey`/`Invoke` call that re-entered
native code rethrows it on return. That includes a PROPERTY SETTER whose native call can fire a callback
(`Slider.Value = 7` runs `on_change` inside the call): the generator emits `status = …;
Tree.RethrowIfParked(); ThrowIfError(status)` for every setter of a control with a callback, and the frozen
templates (`Checkbox.Checked`, `TextInput.Text`, `TextArea.Text`, `List.SetSelected`) do the same, so the
handler's exception surfaces from the assignment and not from the next unrelated call. An exception
escaping an unmanaged callback aborts the process.

### 4a. A variable-count string result crosses through a sink

A callback returning a variable NUMBER of strings (Repl's `on_candidates`) cannot use §4's out-buffer. A
fixed out-array caps both the count and the bytes, and the "needed vs fit" retry that makes
`prism_tree_row_text`'s cap safe is unavailable to a callback: asking again re-runs the caller's code. The
ABI's one shape for it:

```c
typedef struct PrismStrSink PrismStrSink;   /* opaque, tree-owned */
int32_t prism_strsink_push(PrismStrSink* s, const uint8_t* ptr, size_t len);
typedef uint8_t (*prism_strlist_fn)(PrismControl* control, const uint8_t* in, size_t in_len,
                                    PrismStrSink* out, void* user);
```

The library hands the callback a sink; the callback pushes each string, which is copied in at the push
(§3) — the caller's bytes live only for that one call, so a GC-movable string is pinned for one `fixed`,
never across the callback's return — and returns 1 to commit what it pushed or 0 for "no result".

- **Validity window.** A sink is writable only during the callback that received it. Its record is
  tree-owned and reused, so a push after the callback returned reaches a live record and is
  `PRISM_ERR_STATE` — checked, not UB (after `prism_tree_destroy` it dangles like every handle, §7). A
  sink is open for at most one callback at a time: a callback may re-enter its own tree (only
  `prism_tree_destroy` and `prism_tree_run` refuse from inside one), so a re-entrant invocation of the
  same consumer's hook while its sink is open yields no result without calling back, rather than
  interleaving two lists.
  **The check is record-scoped, not call-scoped** (01M28PCSY finding 3): `open` says whether the record
  is CURRENTLY inside *some* callback of this consumer, not whether the `PrismStrSink*` a caller is
  holding was minted for *that specific* call — the pointer is the same address every time (one record,
  reused, per "Borrowing is the consumer's contract" below). A caller that (already in violation of the
  validity window above) keeps the pointer past its own callback's return and pushes into it once the
  record has been REOPENED for a LATER call of the same consumer lands its push in that later call's
  list, silently, with `PRISM_OK` — the check catches push-after-CLOSE, not reuse-of-a-stale-but-now-
  reopened handle, so "checked, not UB" is a narrower guarantee than it reads: no memory is ever
  corrupted, but a misbehaving caller can corrupt the WRONG call's *data*. Closing that gap needs the
  value the callback is handed to change identity every call (an explicit per-call token, or a rotating
  address) rather than one fixed record resolving to whatever is currently open — an ABI-surface change,
  not a cheap addition to the current shape; deferred until a real caller needs it. A single-threaded
  caller that respects the validity window (every consumer this library ships) never hits this. A push
  from a SECOND thread is a separate, pre-existing contract violation (§8: no locks, one thread) — the
  sink adds no protection there and none is claimed.
- **All or nothing.** A failed push (`PRISM_ERR_NULL` for `ptr == NULL, len > 0`; `PRISM_ERR_OOM`) marks
  the sink failed, and a failed sink is discarded exactly like a 0 return: a consumer never shows a
  silently partial list. The 0 return is also the exception path — C#'s trampoline parks (§4) and returns
  0, dropping whatever was pushed before the throw, so the managed side may enumerate lazily.
- **No count or byte cap.** The storage is the library's own growable buffer on the tree's general
  allocator; the caller only ever passes `(ptr, len)` in, so no allocation crosses (§2). Memory is bounded
  by the largest list the caller itself produced (buffers are reused at their high-water mark and freed
  with the tree).
- **Borrowing is the consumer's contract.** Each consumer owns one sink record (arena, stable address)
  and its buffers. The `[]const []const u8` a Zig control borrows is formed after the callback commits —
  never while a push can still grow the byte buffer under earlier slices — and a consumer invokes the
  callback only when no control still borrows the previous result (§9b's Repl is the worked case).
- **Least authority.** The callback holds write access to its result and nothing else — not the control
  whose hook it is (the per-control push export in Rejected hands it the whole Repl).

A future list-returning callback reuses `PrismStrSink` and `prism_strsink_push` unchanged; only its
typedef (its inputs) is new. §4's out-buffer stays the shape for ONE string bounded by a cap the callee
sees (`out_cap`). C# needs nothing beyond the existing trampoline pattern: decode `in`, run a
`Func<string, IEnumerable<string>?>`, push each UTF-8 encoding inside a `fixed`, throw on a non-OK status.

### 4b. A per-CELL callback: identity is a (row, column) pair

`prism_index_fn` (§4) addresses a control's interactive unit by ONE index, which is exactly right for a
sequence — a Breadcrumb segment, a ContextMenu row, a List item. `TableView`'s control columns are the
first unit that is not in a sequence: a `CellButton` is an embedded interactive `Button` at a (row,
column) in a grid (`table_view.zig`, `views.md`). So the wire gains `prism_cell_fn(control, row, col,
user)` — `prism_index_fn`'s shape with the second coordinate — and nothing else about the idiom changes:
ONE callback registered per CONTROL (`prism_tableview_on_cell_invoke`), each cell's own arena-allocated
`{node, row, col}` ctx recovered by a SHARED trampoline, the TableView's handle as `control` (the cell's
embedded Button is internal and has no handle), `in_callback` tracked so a callback cannot re-enter
`destroy`/`run`.

**Why not pack the pair into the existing `uint32_t`.** A packed `(row << 16) | col` needs an un-packing
convention this header would have to define and every binding re-implement, silently truncates a table
past 65 535 rows, and reads as a plain index to anything that does not know the convention. Two
parameters cost one register and say what they mean.

**The row a callback reports is the DATA row the caller supplied**, bound into that cell's ctx at
construction — so the table's sort permutation, which renumbers DISPLAY rows on every `click_header`,
can never renumber it. A host indexes its own model by the row it handed in.

**Cell buttons are constructor data, hence a major bump.** `prism.Column.buttons` is consumed by
`TableView.init`'s own row build (it is what turns a `CellButton` into the cell's child control), so no
post-construction setter can place one without rebuilding every row — and `setRows`, the rebuild, also
resets sort state and drops any cell augmentation. `prism_tableview_new` therefore takes a `buttons`
parameter, `PRISM_ABI_MAJOR` 3 → 4: not a struct growing (§9b's two bumps) but the ctor's ARITY changing,
which an old caller's call site cannot even compile against. The alternative — a second constructor
beside the first — was rejected: `spec.zig` carries one ctor row per control and that row IS the
generated descriptor mirror, the generated ctor test and the C# signature, so a second ctor would fork
the table's own model of a control to avoid a recompile every in-tree consumer gets for free (§12).

**One flat descriptor array, keyed by (row, col)** — `PrismCellButtonDesc{row, col, label, cap,
invoke_caps}`, the same flat shape the cells themselves already cross in, and the only one expressible as
a single `items_struct`. A column MENTIONED by any descriptor must be covered contiguously from row 0:
exactly rows `0..k-1`, each once, `k <= rows_n`; anything else is `PRISM_ERR_ARG`. This is the
Invariants' no-silent-clamp rule applied to a shape that cannot represent the alternative —
`Column.buttons` is a slice parallel to the rows, so a HOLE has no representation and a missing middle
row would silently become some other row's button. A trailing gap is the legitimate `k < rows_n` case:
rows past `k` stay text cells.

**`invoke_caps` is per CELL, which is why it rides the descriptor.** It is the cap-set the cell PRESENTS
on keyboard activation (`Button.invoke_caps`; a pointer click presents the viewer's own). There is no
control-level field for it here — `prism_control_set_invoke_caps` stays `PRISM_ERR_KIND` on `.tableview`
for exactly that reason — and omitting it would have recreated the BUG-3 asymmetry (an action that fires
from a click and is silently dead from the keyboard) one control further on. It is the first
`DescFieldKind.caps` field: a `(const uint16_t*, size_t)` pair inside the descriptor, widening the same
way a `.str` field already does.

**A cell button's keyboard path is the cell cursor plus `prism_tableview_key` Enter**; a click reaches
it through whatever pointer source the host runs — the native backend under `prism_tree_run`, the
host-embed seam's `prism_tree_pointer` (§9c), or a host routing its own device through hit-testing.
Both paths are cap-checked identically (`hit_test.pointerDown` → `invokeAction`), and both report through
the same registered callback.

### 5. Booleans are `uint8_t`, enums are their wire tags

`bool` has no fixed ABI width across marshallers; `uint8_t` does. Verbs cross as `verbId` (the
`wire_sink.zig` stable tag — the C ABI adopts the wire's numbering rather than inventing a third),
caps as `uint16_t` (`Cap`), roles likewise. Every enum read off the boundary goes through a checked
conversion; a garbage tag is a status code, never an `@fromBackingInt`.

### 6. Signals: a fixed instantiation set, from a census

`str`, `u8`, `u32`, `f32` — one `new/set/get` triple each, plus the per-control `bind` exports
(`prism_textblock_bind_text(tb, str_sig)`). The set is the measured one (red-team census, 2026-09-05):
every `bindX` in `src/controls` binds `[]const u8` (4 controls), `usize` (5, plus `RadioButton` which
takes its group signal at *construction*), `f32` (4), or `u8` (3); no control binds `bool` or `i32`, so
neither is exposed — a kind with no binder is dead surface. `u32` carries prism's `usize` indices. A
signal is a tree-owned node like a control (destroyed with the tree), and a signal's bind slots are
finite (`MAX_SUBS = 16`): the 17th bind is `PRISM_ERR_FULL` (the Zig API returns `error.TooManySubscribers`).

### 7. Status codes, never panics

Every export returns `int32_t` (`PRISM_OK = 0`, negative errors) or a nullable handle, and a NULL
handle's reason is readable through `prism_tree_last_error` (one function, generator-friendly, sound
under §8's single thread — an out-status on every constructor would double the generated surface).
`prism_tree_destroy` returns a status too, so it can *refuse* while `run` or a callback is on the stack
instead of freeing the tree under the loop. Every Zig error is caught at the boundary and mapped. A precondition the C layer *can* check (null, kind, a
child already parented, an over-`ID_MAX` id) is checked; one it cannot (a pointer that was never a
handle) is documented UB, as in any C API.

**NULL with a count is NULL, everywhere (01M970B8B).** Every `(ptr, len)` pair, every array and every descriptor string field
(`label_ptr`/`label_len` of an accordion section, breadcrumb segment, tree node, table column, menu row) with `ptr == NULL`
and `len > 0` is `PRISM_ERR_NULL`, never treated as empty and never an abort. An input pair is read through the
`cabi.sliceOf` family (`sliceOf`, `sliceOfU16`, `sliceOfControls`, `capSetOf`, and `copyStrArray` for a `(ptrs, lens)`
array), which returns the error, so a read cannot skip the guard: `prism_tree_run`'s title and quit keys,
`prism_statusbar_new_widths`' widths, `prism_tree_set_focus`' controls and `prism_tree_preedit`'s text included. An export
may also test the pair by hand ahead of its other checks, so that NULL is answered before a state or argument error
(`prism_control_invoke`, the pointer exports); that is the same answer, taken earlier. Two exports have a reason to act
before the read: `prism_strsink_push` marks its sink failed first, and an OUT buffer's `(buf, cap)` (`prism_tree_row_text`,
`prism_tree_semantic`) has nothing to slice, only a write to guard. A
descriptor's strings are checked before any child is parented, so a refused constructor leaves every handle it was given
adoptable; `copyStrArray`'s per-ELEMENT rule (a NULL `ptrs[i]` is an empty string) is the one documented exception. A
constructor that runs out of memory is `PRISM_ERR_OOM` (not `PRISM_ERR_ARG`) and likewise parents nothing. So is a run:
`prism_tree_run` answers `PRISM_ERR_OOM` for `RunError.OutOfMemory`, like every other export (it said `PRISM_ERR_IO`).

### 8. Threading: one thread, the one that entered `run`

No locks. Verified against the backends: the terminal loop polls `readByte` synchronously, and the win32
`on_tick` fires from `WM_TIMER` inside the window procedure on the pumping thread — prism never fires a
callback from another thread. The tree records nothing about threads; the contract is documented and the C# wrapper
enforces it (it captures the constructing thread and throws on cross-thread use — that check is
cheap in managed code and free in the native layer).

### 9. The headless seam is a first-class export, not a test hack

`prism_tree_layout(tree, root, w, h)` measures + arranges the root into a tree-owned cell `Surface`
of that size and renders it; `prism_tree_row_text(tree, y, buf, cap, &len)` reads a row back as
UTF-8 (continuation cells skipped, a lone control byte, C1 included, shown as `?`: `Surface.rowGlyphs`, the rule `Surface.dumpPlain` shares); `prism_tree_key(tree, key)` routes
a key through a `FocusRing` over `prism_tree_set_focus(tree, controls, n)` (an arrow by `handleArrow`, as a real
run does: the focused control alone, never the ring; ABI 4.9, declined arrow 0 since 01M9VBGEE);
`prism_control_invoke(control, verb, caps, n)` drives a verb the way an agent would. It answers `PRISM_ERR_DENIED` (cap not held), `PRISM_ERR_NOT_FOUND` (no such verb) and `PRISM_ERR_STATE` (the control is disabled: a disabled control refuses every verb, and so does a click or Enter on it). A verb registered with a NULL callback is a discoverable, cap-gated action with nothing to run: presenting the cap is `PRISM_OK`. (The web host answers `refused` for the same action, accessibility-web.md: its mirror cannot tell an unwired action from a refused one, while a C caller registered the verb itself and reads the status.) Together they let
a C# test build a tree, assert the rendered text, click a button, and assert the bound text changed —
on Linux, with no TTY, in milliseconds. The SHAPE is what an embedding host needs — host-driven,
non-blocking, pull-based — so these are not test-only; the OUTPUT is a text grid, which is why the
host-embed mode gets a pixel twin of this seam rather than reusing it (§9c).

### 9a. The overlay layer crosses too (01M1TT62Z)

`render/overlay.zig`'s `OverlayLayer` — float a control subtree ABOVE the main tree at an absolute
rect, hit-tested first — gets its own C surface on `PrismTree` rather than staying host/Zig-side only:
`prism_tree_overlay_push(t, c, x, y, w, h)`/`prism_tree_overlay_pop(t)` manage a fixed
`PRISM_MAX_OVERLAYS`-deep stack of borrowed handles (`PRISM_ERR_FULL`/`PRISM_ERR_STATE` at the two
edges; pushing a control that is already an entry is `PRISM_ERR_STATE` too: open is membership); `prism_tree_overlay_is_empty`/`_top`/`_hit_test` are the read-only primitives a host builds its
own dismiss/routing POLICY on top of — the layer stays a pure mechanism (`Popup`'s doc comment: outside-
click/modality is the host's call). `hit_test` is the primitive a host with its OWN pointer source (a
native message loop) routes atop — and remained the ABI's *only* pointer-shaped export until §9c's
host-embed seam grew `prism_tree_pointer`, joined by §9d's `prism_tree_pointer_move`; both consult this
layer top-down before the main root (the move through `OverlayLayer.pointerMove`, the layer's own hover
twin). The DISMISS half is still the host's: `prism_tree_pointer` reporting a NULL hit while the stack
is non-empty is the outside-click, not a decision about it. (Zig hosts driving a `PointerRouter` can opt an entry
into light-dismiss with `OverlayLayer.setDismissOnOutside`, default off — the C surface has no such flag yet.) Every other control's click equivalent remains
`prism_control_invoke`, called directly against a known handle.

Two integration points, not a bolt-on: the headless seam (§9) composites the overlay stack over
`surface` after every `prism_tree_layout`/`prism_tree_frame` repaint — `prism_tree_frame`'s incremental
contract only re-renders when the root is visual-dirty, so an overlay change that doesn't otherwise
dirty the root forces a `Scheduler.invalidateAll` rather than adding a second, separate repaint path
(§9b, "The overlay's changes"). `prism_tree_key` (§9) applies the ONE key rule every projection shares
(`rendering-projections.md` §3a): the topmost entry that takes keys (a wired `on_keystroke`) owns the keyboard,
exclusively — consumed or not, no key reaches the tree behind it. A key-transparent entry (no `on_keystroke`)
passes keys through to the owner beneath it, so only a layer with no owner at all leaves the key to the
FocusRing. `OverlayLayer.routeKey` is that rule (`keyOwner` names the owner), and
both terminal loops apply it through `prism.routeLoopKey`, so a headless host and a real run agree key
for key. A ContextMenu is a key owner (its generic `on_keystroke`, §9b); the Repl's CompletionPopup is
key-transparent, driven through the focused Repl (`rendering-projections.md` §3a, point 3).

`PrismControl*` handles returned by `_top`/`_hit_test` are recovered from the raw `*prism.Control` the
Zig layer hands back via a linear scan of `Tree.node_list` (`Node.control()` is NOT the node's own
address — `body` isn't the struct's first field, so there is no cheap `@fieldParentPtr` back to `*Node`
for an arbitrary `*Control`); not hot, called only from an occasional host-driven hit-test/dismiss
check. The C# side reuses the SAME `user`-pointer registry every `Control` already pins itself into
(`prism_control_set_user`, §4) rather than adding a second one.

The three controls this primitive was built for each needed MORE than the primitive once checked against
it: `ContextMenu` a recursive item descriptor (a flat `PrismMenuItemDesc` cannot express a branch) and
`Repl`'s `on_candidates` a variable-count string result (§4's out-buffer returns one string) — both ruled
in §9b — while `TableView`'s `CellButton` was never an overlay consumer (an embedded `Button` painted
in-cell; `01M28J533`, landed as §4b's per-cell callback).

### 9b. The overlay's consumers: the ContextMenu cascade and the Repl completion popup

Both float through §9a's `tree.overlay`; neither adds a second layer.

**ContextMenu: one descriptor carries the whole menu tree.** `PrismMenuItemDesc` carries a `uint8_t
depth`: a menu is one §3a array of `{label_ptr, label_len, cap, is_separator, depth}`. The constructor
rebuilds it as the cap-carrying `Item.sub_items` tree — never the neutral `menu.MenuItem.children`, which opens
children at PUBLIC and would drop every row's declared cap — so `attenuateChildCap`'s membrane applies at
each open exactly as for a Zig caller, and the win32 projection, which walks `sub_items` eagerly into a
`TrackPopupMenuEx` cascade (`appendContextMenuItems`, win32.zig), gets the complete tree at construction.

- A branch row carries no action — `menu.MenuItem`'s own rule, and its semantic stub already projects
  `.scroll`, not `.invoke` — so `prism_contextmenu_activate` on a highlighted branch fires nothing;
  `open_submenu` is how a branch is entered. Its `cap` gates the open and bounds what its children may
  require.
- A branch has at most `PRISM_MAX_SUB_ITEMS` (`MAX_SUB_ITEMS`, 64) direct children, else `PRISM_ERR_ARG`:
  the Zig `openSubmenu` drops the rest silently, and this boundary never clamps silently (Invariants).
  The same holds for every level's semantic face, the root included: more than 64 non-separator rows,
  or labels past the face's name arena, is `PRISM_ERR_ARG` (`ContextMenu.semFaceFits`) rather than a
  face that silently omits rows.
- `on_invoke` is registered on the ROOT and reports the fired row's §3a index at any depth;
  `prism_contextmenu_on_invoke` on a cascade child is `PRISM_ERR_STATE`. The C# wrapper keeps the list it
  flattened, so its `Invoked` hands back the `MenuItem` itself.

Adding a field to a shipped descriptor is an incompatible header change — `PRISM_ABI_MAJOR` 2 by the
header's own versioning rule — and still the right trade: a depth-0-only array IS the flat menu, so there
is one constructor rather than a flat one beside a tree one (Rejected), and every consumer of this ABI is
the in-tree C# binding, regenerated from the same table (§12). The TreeView parse alignment (`01M28K41M`)
rides the same bump, so the ABI breaks once.
**Not because the struct grows.** `depth` lands in what was `PrismMenuItemDesc`'s own TAIL PADDING —
`sizeof(PrismMenuItemDesc)` is 24 on x86_64 / 12 on i686, unchanged before and after (measured:
`@sizeOf`/`@offsetOf` on both targets), so the stride an array of these walks never moves and no LATER
field shifts. The break is semantic, not a layout/size mismatch: an old C caller, compiled against the
4-field struct, never writes that byte (it was padding it had no reason to touch), so whatever was
already sitting in that stack/heap memory reads as `depth` under the new library — `PRISM_ERR_ARG` from
`checkDepthSeq`'s validation when the garbage doesn't parse as a valid depth sequence, or a silently
mis-shaped menu on the unlucky run where it does. The major bump exists to force a recompile against the
new header (which zero-initializes or explicitly sets `depth`), not because any offset moved.

**A row's automation id (01M296ERP) — the SAME major bump's rationale, but this time the struct actually
GROWS.** A `ContextMenu` row's `menu_item`/`cap`/`is_separator` are author-declared content, exactly like
a Button's `.control.id = "run"` is — Enix's semantic-ui.md §Relocation's ruling that the act address is an
author-assigned TEXT id, never a positional/derived one, binds AUTHOR-facing controls, and a menu row's
label/action/cap ARE the author's declared automation surface (not a composite's internal glyph, which
that same ruling exempts). So `PrismMenuItemDesc` gains `id_ptr`/`id_len` — the SAME `(ptr, len)` shape
every other `.str` desc field already uses (`label_ptr`/`label_len`) — and the constructor
(`buildMenuLevel`, `tools/frozen/contextmenu.zig.txt`) copies it straight onto the built `Item.id`
(`context_menu.zig`), which `deriveSemFace` copies verbatim onto that row's re-derived stub on every walk.
Empty (a C caller passing `NULL`/`0`, or a C# `MenuItem` built without `Id`) is not a special case here —
it is the ordinary "no id" state every other actable `Control` already has, and the EXISTING id
authoring gate (`wire_sink.zig`'s `SemanticWire.open`, unchanged by this) withholds that row's verb
(`FLAG_BAD_ID`) exactly as it always has for an unaddressable actable node.
**Unlike `depth`, this does NOT land in tail padding.** Two more fields — a pointer plus a `size_t` —
need 16 more bytes on x86_64 (`sizeof(PrismMenuItemDesc)` 24 → 40) and 8 more on i686 (12 → 20), measured
via `@sizeOf` on both targets: there is no spare padding this size lying around after `depth`. So an old
caller's array-of-`PrismMenuItemDesc` stride is flatly wrong against the new library, not merely reading
a byte it never wrote — the break is a genuine layout change on top of `depth`'s semantic one, and both
still ride a single bump (`PRISM_ABI_MAJOR` 2 → 3, minor resets to 0) for the same reason as before: one
recompile, not two. Every hand-written `PrismMenuItemDesc{...}` literal in this tree (the frozen
`cabi_test.zig` suite, the generator's own `MenuItemDesc` test-value template in `tools/gen-cabi.zig`)
needed the two new fields added by hand — the type has no default for them (matching every other `.str`
desc field), so a stale literal is a compile error, not a silent zero-fill.
**Why the id lives on `Item`, not derived from the row's position.** `ContextMenu`'s semantic stubs are
re-derived from `items` at the menu's current address on EVERY walk (`deriveSemFace`, 01M28T85G BUG 6) —
there is no persistent per-row `Control` an author could stamp an id onto once, the way a Button author
writes `.control.id = "run"` at construction. An id computed from the row's flat index or its label would
have looked plausible and been WRONG: an index-derived id shifts the moment a caller inserts a sibling
row anywhere earlier in `items` (a rebuild an agent's own stored automation script cannot see coming),
and a label-derived one collides on any duplicate label or breaks under localization — the same failure
class a derived-over-the-live-set identifier always has once the population it is derived from changes
under it (session-rag finding 20260728182455, about a completely unrelated tool, names the identical
mechanism). So the id has to be data the author supplies and that travels with the `Item` value itself,
immune to the array's own shape — which is exactly what `Item.id` is: copied onto the stub verbatim, never
recomputed from `deriveSemFace`'s own loop index.

The exports, all against `tree.overlay`:
- `prism_contextmenu_open(c, ax, ay)` — push a ROOT menu (`ContextMenu.open`; opened without the keyboard, so nothing is highlighted until `prism_contextmenu_move`, and `prism_contextmenu_highlight` reads `UINT32_MAX`; the C ABI's context callback carries no source yet) at `ContextMenu.rectFor(items, ax, ay, area)`.
  The library sizes it because only it can: the width is the widest mnemonic-stripped label in display
  cells plus the branch-glyph column, which a binding would otherwise re-derive from `parseMnemonic` and
  `displayWidth`. `area` is the live projection's surface — `OverlayLayer.bounds`, which the running
  loop publishes every frame while `prism_tree_run` is up and the last `prism_tree_layout` sets otherwise,
  so a menu opened from `on_tick` clamps to the screen the user sees. `PRISM_ERR_STATE` before any
  projection has composited, on a cascade child, or on a root already in the overlay (a new anchor is
  never silently ignored). A caller placing the menu by hand still has `prism_tree_overlay_push`.
  The menu floats from the projected root (a null anchor: `prism_tree_semantic` of any root carries it) and is sized in the
  pixel session's unit (`ContextMenu.openIn`), so a pixel host's menu is sized in pixels and its pointer rows are pixel rows
  (01M9RQX5H: unanchored it was sized in cells, an 8x4-pixel sliver; 01M9RXPD3: a pixel menu's rows were still hit-tested in cells).
- `prism_contextmenu_open_submenu(c, caps, n) -> PrismControl*` — open the highlighted branch's child
  beside `c`'s own overlay entry (`subRectFor`) and return the child's handle, or NULL with
  `prism_tree_last_error`: `PRISM_ERR_STATE` (`c` not in the overlay, highlight not a branch, no render
  area), `PRISM_ERR_DENIED` (the branch cap not held), `PRISM_ERR_FULL` (`PRISM_MAX_OVERLAYS`). It is
  highlight-relative, like `activate`.

**The keyboard.** While a menu is the topmost entry it owns the keyboard (§9a's rule) in
`prism_tree_key` and `prism_tree_run` alike, through the core ContextMenu's own `on_keystroke`: Up/Down move the
highlight; Enter/Space fire a leaf (then the whole cascade closes) or enter a branch; Right enters a
branch; Left closes a cascade child; Escape closes the menu level it is pressed in. Entering a branch runs
the same open as `prism_contextmenu_open_submenu`. The caps the keyboard presents — for a leaf and for a
branch's gate — are `prism_control_set_invoke_caps` on the root (PUBLIC until granted, as for a Button);
a cascade child copies its parent's into its own storage at every open, so a later re-grant never leaves
a child reading freed memory. The run loop has no other key path to a menu — `prism_tree_run` offers the
host no key hook — so without the menu's own `on_keystroke` it is display-only there, and an Escape meant for it
falls through to the loop's quit path.
- `prism_contextmenu_close_submenu(c)` — close the cascade opened FROM `c`: its open child and everything
  that child opened; `PRISM_OK` when nothing is open. Closing the key-owning (topmost) menu is plain
  `prism_tree_overlay_pop`.

**Who owns a child.** One child Node per branch row, allocated from the arena on that branch's first open
and REUSED on every re-open, which only resets it for the open (highlight back to the first row): the Node
owns fields on the child's control — the `ctx` its trampolines find it by, a name, an id, the caller's
action slots — and a re-initialization would wipe them (a reopened child's `prism_control_invoke` once
dereferenced a null `ctx`). Never a Node per open: the arena frees nothing, so per-open allocation
grows without bound across open/close cycles — the per-keystroke arena leak TreeView already paid for (R2,
01M1TAHM6C). The child is tree-owned like every handle (§2); typed `.contextmenu`, so `move`/`activate`/
`highlight` drive it unchanged; born `parented`, so no layout constructor can adopt it into the main tree;
and its handle is the same on every open of that branch, so a binding adopts it once
(`prism_control_set_user`) and `prism_tree_overlay_top`/`_hit_test` resolve to that wrapper thereafter.
- At most one open child per menu: opening a different branch of `c` first closes the cascade open from
  `c`; reopening the branch already open returns its handle unchanged.
- Open-state is READ from `tree.overlay`, never cached on the menu, so a host's generic
  `prism_tree_overlay_pop` (Escape or Left-arrow in the topmost menu) cannot desynchronize it.
- C#: `MenuItem` carries `Children` and is flattened exactly as `TreeView` flattens `TreeNode`;
  `ContextMenu.OpenSubmenu(caps)` returns the child's wrapper — the same object for the same branch.

**Repl: one registration wires the popup seam.** The Zig hooks carry `(*Control, prefix, ctx)` —
`on_candidates` and `on_complete` alike, `on_eval`'s shape. A ctx-less hook cannot be trampolined —
the trampoline has no way to find its node — and pushes a Zig caller into globals (prismsh.zig's
`completeWord` reaches its state through `g_comp_*`).
- `prism_repl_on_candidates(repl, prism_strlist_fn)` — non-NULL wires the whole seam: `popup` is a
  Repl-owned CompletionPopup Node (allocated once, on the first registration; born `parented`) and
  its layer is `&tree.overlay` (the Zig seam is one `?PopupSeam{ popup, layer }`); NULL unwires it, closing an open popup. There is no
  `set_popup_layer`: the ABI has one layer per tree (§9a), so such an export would have nothing to choose.
  From inside this Repl's own `on_candidates` callback it is `PRISM_ERR_STATE`: the Tab in flight is about
  to show its result through the seam, so the seam can't be torn down or re-pointed under it.
- `prism_repl_popup(repl) -> PrismControl*` — the popup's handle (NULL with `PRISM_ERR_STATE` while
  unwired), so a binding adopts it before `prism_tree_overlay_top` can return it.
  `prism_completionpopup_on_accept` on that handle is `PRISM_ERR_STATE`: the seam owns the popup's accept
  hook, which applies the choice to the Repl's input.
- The candidates the popup borrows (`CompletionPopup.candidates` is caller-owned, never copied) are the
  Repl's §4a sink storage. `on_candidates` fires only on Tab with the popup CLOSED — while it is open
  `Repl.onKeystroke` routes every key to the popup (Escape closes it) — so the storage is never rewritten while
  borrowed. "Open" is the popup's membership in `tree.overlay` and nothing else (the rule the cascade
  follows below), so every close — the Repl's own, an unwire, a host's generic `prism_tree_overlay_pop`
  — is a whole close, and the Repl never routes keys to a popup that is no longer there.
- **CompletionPopup's own semantic face (01M296F5M).** Each candidate projects as a `.listitem` stub
  (name = the candidate, `selected` on the cursor row), derived fresh at the popup's current address on
  every walk exactly as `ContextMenu.deriveSemFace` is (bounded to `CompletionPopup.MAX_SEM_ITEMS`, the
  surplus dropped from the FACE only — the visual render still scrolls through every candidate). §4a's
  sink itself keeps NO count or byte cap (unchanged — that invariant is about the sink's own growable
  storage), but this Repl seam is where the never-clamp-silently rule bites anyway: `repl.zig`'s Tab
  handling calls `CompletionPopup.semFaceFits` on the committed candidate list and, on a list too long
  for the face, discards it WHOLE — as if `on_candidates` had returned nothing — rather than opening a
  popup whose a11y projection would silently show only the first `MAX_SEM_ITEMS` rows while the visual
  popup scrolled through all of them. The same shape as ContextMenu's own C-ABI construction path
  refusing (`PRISM_ERR_ARG`) an over-long item list instead of dropping the surplus quietly; here there
  is no synchronous C-caller status to carry the refusal (the sink fires deep inside the Repl's own key
  handling), so it reuses §4a's existing all-or-nothing discard the same way a failed push already does.
- A FOCUSED Repl is offered Tab before the FocusRing cycles focus (`Control.wants_tab`), so both
  completion seams work through `prism_tree_key` and in `prism_tree_run`; it declines Tab (and focus moves
  on) when neither seam has anything to do. The popup opens below the input row when it fits the layer's
  `bounds`, else above it, so a bottom-row Repl's popup stays on the surface.
- The suffix seam's `on_complete` returns one string bounded by a cap the callee sees: `prism_eval_fn`'s
  contract, reused (`01M28K4A8`).
- C#: `Repl.OnCandidates` (`Func<string, IEnumerable<string>?>`), adopting `prism_repl_popup`'s handle on
  first set.

**The overlay's changes are read straight off the layer, per consumer** (01M28PCSY finding 5 retired a
hand-maintained per-export list; 01M28T85G made the signal per consumer). The layer carries a change
GENERATION: `OverlayLayer.push`/`pop`/`remove`/`clear` bump it as part of the mutation itself, and an
entry's own repaint request — a menu highlight moving, anything that invalidates inside an entry — is
folded into it on the next look (an entry is a root, so its invalidation has no main-tree parent to reach).
Each consumer that composites the layer keeps its OWN last-seen generation and asks
`OverlayLayer.changedSince`: the headless seam's is `Tree.overlay_seen`, each run loop keeps a local one.
So every C export that can touch the overlay (`prism_tree_overlay_push`/`_pop`,
`prism_contextmenu_open`/`_open_submenu`/`_close_submenu`, `prism_repl_on_candidates`) and every control
that pushes/pops through the Zig `OverlayLayer` API directly (the ContextMenu keyboard, the Repl's Tab
handler) produce the signal just by mutating the one `tree.overlay` value, and no consumer can consume a
change another still has to draw. A single read-and-cleared bit could: a host that opened a menu from
`on_tick` and polled `prism_tree_frame` cleared it before the running loop saw it, so the menu was never
drawn (or a close never erased).

Both consumers render wherever `tree.overlay` is composited — the headless seam (§9a) AND, since
`01M28K3PP`, `prism_tree_run`'s `.terminal` mode: `prism_tree_run` forwards `&tree.overlay` through
`run_app.Options.overlay` to whichever `.terminal` arm handles the run (hosted `terminal.zig`'s
`runOpts`, or freestanding `run_app.zig`'s `runEnixTerminal` — both share `Options`), and each folds a
change it has not seen into the SAME `Scheduler.invalidateAll` the headless seam uses, with the composite
(`OverlayLayer.render`) running right after, and publishes its own surface size as `OverlayLayer.bounds`.
Key routing is §9a's one rule in both loops (`prism.routeLoopKey`). `.native`
mode does not composite the layer; it reconciles each entry into an owned native surface (an OS menu, a
popup shell), with the layer as the one source of open-state in both directions — the contract is
`rendering-projections.md` §3a. Its ABI consequence: under a native run every
placement export speaks the native layout's unit — `prism_tree_overlay_push`'s rect and
`prism_control_rect` are client pixels, and `prism_contextmenu_open`/`_open_submenu` size against the
running window's client area, so the tree's render area is the live projection's, not only the last
headless layout's.

**"Client pixels" means PHYSICAL device pixels, and the device-independent unit is the CELL.** The
question a scaled display forces — *which* pixels? — has one answer because the native window is
**Per-Monitor-V2 DPI aware** (`win32.zig`'s `enterPerMonitorV2`, entered on the thread that opens the
window and held for that window's whole life, restored in `deinit` — thread-scoped rather than
process-wide so a host's own windows are never re-scaled as a side effect of opening a prism one).
Holding it for the whole life, not just across `CreateWindowEx`, is load-bearing: **DPI virtualization
is a property of the CALLING THREAD as much as of the window**, so a `GetClientRect` issued from a
thread that has been put back to unaware returns VIRTUALIZED coordinates for a genuinely aware window.
Under PMv2
nothing is virtualized: `GetClientRect`, screen coordinates, `prism_control_rect` and an overlay entry's
rect are all the same physical-pixel space, so a host may freely mix a coordinate it got from its own
message loop with one it got from prism. A DPI-UNAWARE window is what makes those two spaces disagree,
silently and only on a scaled display — which is the state this ABI shipped in until 2026-09-14
(measured at 216 dpi: a window bitmap-stretched by the OS, reporting logical pixels that were 2.25× off
the screen's).

This does not put a display-dependent number in the authoring model, because the authoring model was
never in pixels: a prism tree is written in CELLS (`Grid.Track.fixed = 12` is twelve character-cells),
and the native projection converts through the window's own font metrics (`unit_w`/`unit_h`), which are
themselves primed at the window's DPI. Cells are to prism what DIPs are to WPF/WinUI — the unit that
survives a scale change — and pixels appear only at the projection boundary, on both sides of it at
once. A C ABI caller placing an overlay from a `prism_control_rect` it just read is therefore correct at
every scale without converting anything. The native window publishes that client area as `OverlayLayer.bounds` on every sync,
exactly as each terminal loop publishes its surface size, which is what makes `prism_contextmenu_open`
(whose `PRISM_ERR_STATE` means "no projection has composited yet") work under a native run at all.

### 9c. The host-embed pixel seam — the third hosting mode (01M1TT63N)

**The three hosting modes are distinguished by who owns the window and who owns the loop.**
`prism_tree_run` covers two, and in both prism owns BOTH: **terminal** (every OS — prism takes the tty,
raw mode, alt-screen, and blocks in its own frame loop) and **native USER32** (Windows — prism opens an
HWND, maps each leaf control to a real child widget, and blocks in the message pump). The third is the
one a **WinForms / WPF / Avalonia host** needs, and it is defined by the negation: the host already owns
its window and its message loop, so it can call neither. It wants to be *handed content*.

**Why it needs its own seam rather than reusing either of the other two.** Against `prism_tree_run` the
objection is structural — a blocking call cannot be made from inside a live message pump, and an
HWND-per-leaf projection cannot be hosted inside an Avalonia canvas or a WPF visual tree that draws its
own controls. Against §9's cell seam the objection is narrower and sharper: that seam has exactly the
right *shape* (pull-based, non-blocking, the host drives) and exactly the wrong *output*. `row_text`
returns UTF-8 rows, so a host can assert on a tree and cannot draw one — a beveled button is not
expressible as text. And §9a's layer is honest that "this ABI genuinely has no pointer/mouse surface at
all": a host that owns a window owns a mouse, and had nowhere to send it.

So the library's stepped pixel host, `PixelSession` (`rendering-projections.md` "Pixel hosts") — the
`paintSurface` recursion, the truecolor `PixelSurface` and the state a presenter keeps between calls — gets
the §9 treatment. The seam is that session crossed: a C host, `runApp`'s window mode and the browser host
step one implementation, and the tree owns one session rather than the pieces of one.

- `prism_tree_layout_px(t, root, w, h, theme)` measures + arranges at **pixel** extent and paints into a
  tree-owned `PixelSurface`; a size change reallocates and forces a full repaint, exactly as
  `prism_tree_layout` does for cells. A host calls it from its **resize** handler.
- `prism_tree_frame_px(t, &painted)` is the incremental twin of `prism_tree_frame` — the **paint**
  handler's call, so a repaint is not a relayout, and `painted == 0` tells a host to skip the blit.
- `prism_tree_pixels(t, &ptr, &w, &h, &pitch)` **borrows** the `0x00RRGGBB` buffer. Borrowed, not
  copied, because a copy across the boundary would be a second full-frame allocation per frame on the
  path most sensitive to it; the lifetime rule is §3's, one seam out — valid until the next
  `_layout_px` (which may reallocate) or `destroy`, repainted **in place** by `_frame_px`, so the
  pointer survives a frame and the contents do not.
- `prism_tree_pointer(t, x, y, caps, n, &hit)` routes the host's own device through
  `hit_test.pointerDown`: overlay stack top-down first (the order `prism_tree_key` already routes keys
  in), then the main root.

**Pixels are the unit on BOTH sides of this seam at once, which is what makes it usable at all.** The
tree is arranged on the pixel `LayoutContext`, so `prism_control_rect` reports pixels here (§9b's rule,
extended: a placement export speaks the ACTIVE projection's unit) — and a host therefore passes its
client-area mouse coordinate to `prism_tree_pointer` **unconverted**, and can place an overlay from a
rect it just read. The authoring model is untouched by this: a prism tree is still written in CELLS, and
pixels appear only at the projection boundary (§9b, "Client pixels").

**The overlay layer composites here too, through `OverlayLayer.paintPixels`** — `render`'s pixel twin,
because under a pixel `LayoutContext` an entry's rects are pixel coordinates and a cell render of it
would be mispositioned exactly as the main tree's would. §9a's per-consumer generation rule is why the
seam keeps its own `px_overlay_seen`: a host polling `_frame_px` must not consume an open/close a cell
caller still has to draw. And the ARRANGE half of that composite is load-bearing beyond the pixels —
`hitTest` needs absolute rects on an entry's CHILDREN, so a layer that were hit-tested but never
composited would route every click to the entry ROOT and look correct while being wrong.

**A click is cap-checked identically to an agent's verb.** `hit_test.pointerDown` routes through
`invokeAction`, the same enforcement the semantic projection uses to *hide* the action — so the fact
that a host now has a pointer opens no hole (`hit_test.zig`: "projection is discovery, invoke is
enforcement"). A denied click still REPORTS its hit (a host wants to move focus or show a denial) and
runs nothing.

**No `in_callback` bracket on the pointer route, deliberately.** The guard belongs on the action
trampoline (§4), which is where it already is, and `prism_tree_destroy` refusing while a click handler
is on the stack falls out of that — a second bracket here would be a second mechanism for one rule.
Item 5's contract is unchanged: a callback may call almost anything on its tree, but not `destroy`/`run`.

**One more refusal: `prism_tree_layout_px(_opts)` from a handler a pixel-seam route is running.** Every export that
routes into handlers (`prism_tree_pointer`, `_pointer_event`, `_pointer_wheel`, `_key_edge`, `_host_focus`,
`_release_input`, and `_pointer_move`, which reaches a Slider's `on_change` while a drag is captured) holds the `PixelSession` it routes into for the whole call, and a relayout replaces and frees that
session, so the export would go on writing the router's capture, the key-edge pairing and the hover into freed
memory. The tree counts those calls (`px_route`) and the relayout answers `PRISM_ERR_STATE`, the same shape as
`destroy`'s refusal and for the same reason: it is refused rather than deferred because a deferred free would leave
the in-flight export routing into a session the tree no longer shows. A host that wants to resize or retheme from
a handler records the request and calls `_layout_px` after the event call returns.

**The cell buffer under the pixel surface stays blank on purpose.** The `CellAdapter` is the fallback
rasterizer for a node with no `paint` body, and this seam never renders the cell tree into it: with
pixel-unit rects a cell render writes at pixel-indexed cell coordinates — mispositioned output that
`Surface.set`'s bounds check merely clips, after a background fill has walked the rect cell by cell at
pixel scale. So a paintless container resolves to the theme background instead, which is the same choice
`prism_windowed.zig`'s native arrange made after that bug was found on metal. Its one consequence up
here: `Scheduler` gained `frameLayout` (the dirty passes without the cell render), because reaching
incrementality through `frame` is exactly what would have required handing it that cell `Surface`.

**Theme is a preset tag, and pixel metrics are supplied unconditionally.** The selector picks the COLOR
identity; `Theme.pixel` is filled in even for a cell-only preset, because a cell theme would make
`BackendPolicy.resolve` veto every node to `.cell` ("no pixel metrics to paint with") and, with the cell
buffer blank, paint an empty window. `PRISM_THEME_DEFAULT` therefore yields a pixel-native black/green
program rather than a refusal — which is Enix's `theming.md`'s own ruling that a palette and its dimensional
metrics are separate choices. The tag is still the SIMPLE form and still the whole of
`prism_tree_layout_px`; §9d adds the general one beside it rather than replacing it.

**C#: `PixelBuffer` is a `readonly ref struct`.** The type system carries the borrow rule that a doc
comment would only describe — a ref struct cannot be stored in a field, captured by a lambda, or used as
a generic argument, so a frame cannot outlive the window in which it is valid. `Data`/`Stride` feed
`WriteableBitmap.WritePixels` and `Bitmap.LockBits` directly; `0x00RRGGBB` is byte-compatible with
`Bgr32`/`Format32bppRgb`/`Bgra8888` on a little-endian host, so the common case needs no conversion.
The ref struct cannot see the tree reallocate, so it also carries the tree and a pixel-layout generation: `LayoutPixels` and `Dispose` bump it, and `AsSpan`/`Row`/`Data` on an older buffer throw `InvalidOperationException` (take `Pixels()` again).

**What no test on this box can reach: the blit itself.** The annex gate is headless (`zig build test` +
the Windows cross-build, and xunit with no display), so the seam is verified up to and including the
buffer's contents, the resize, and the pointer route — and the host-side wiring (blit, resize/paint/mouse
events) and the claimed pixel-format compatibility are unobserved. `01M2M8MF59` is the desktop sample
that would observe them.

### 9d. The pointer half that is not a click, and the caller's own theme (01M2M8MQ7)

§9c crossed the CLICK and a preset TAG. The two knobs it named and did not cross are here, both additive
(`PRISM_ABI_MINOR` 1 → 2): `prism_tree_pointer_move(t, x, y, &hit, &changed)` and
`prism_tree_layout_px_opts(t, root, w, h, *PrismPixelOptions)`.

**Hover is its own export, not an event-kind tag on `prism_tree_pointer`** — because the two differ in
their ARGUMENTS and in their ENFORCEMENT, not in a label. A click takes `caps` and fires through
`invokeAction`; a move invokes nothing, so `caps` on it would be a parameter that means nothing and
invites a host to believe hover is gated. A click's routing also has a step a move has no use for: the
`activate_at`-bearing-ancestor fallback `hit_test.pointerDown` captures during its own descent. One
export with a kind tag would be an export where half the arguments are ignored depending on the tag, and
§5's "a garbage tag off the boundary is a status code" would then owe a whole kind×argument validation
matrix. The library already draws this line — `hit_test.pointerDown` and `pointerMove` are two functions,
and `OverlayLayer` likewise has `pointerDown`, `routeKey` and now `pointerMove` rather than one
`routeEvent(kind)` — so the ABI mirrors its own seam instead of inventing a merged one. Keeping them
apart also keeps "the export that can run a caller's handler" at exactly ONE export.

**The KEYS precedent argues the same way, read carefully.** Keys have one export because a key has one
routing (the topmost entry that takes keys, then the `FocusRing`) and one outcome (consumed or not).
The pointer has two routings that differ at their core — where the target comes from — which is why the
count differs.

**Coalescing is the host's, and `changed` is prism's whole answer to the rate.** A host that owns the
loop (§9c's defining property) may deliver a move per mouse message. prism does not buffer them, for a
structural reason and a cost reason. Structural: this seam is pull-based and prism owns no loop and no
timer here, so a coalescer would have nothing to flush WITH — the host would have to call again to
release the pending move, which is the move call it already had. Cost: the route is a hit-test walk with
no allocation and no invoke; the expensive thing is the REPAINT, and that is already coalesced —
structurally, by the transition rule rather than temporally by a buffer. `hit_test.applyHover` dirties
nothing when the hit is unchanged, so N moves across one control produce exactly one dirty control, and
`*out_changed` hands the host the same fact so it can skip even the `_frame_px` call. A second
coalescer under a message pump that already coalesces would add latency and nothing else.

**`prev` lives in the session the tree owns.** A host has nowhere sensible to keep an opaque control
identity between two mouse messages, and this seam already owns the per-tree state the pointer route needs (`px_root`,
`px_area`). Its handle is cached beside it so the no-transition path — the common one in a move stream —
costs no `controlToHandle` scan, which is what keeps §9a's "not hot" claim about that scan true now that
a pointer event can arrive per message. A `prism_tree_layout_px` (a new session) DROPS the hover, flag
included, and a `prism_tree_frame_px` whose gate ran a layout pass re-resolves it at the last position the
session saw (`PointerRouter.reresolve`), so the flag never asserts a control is under a pointer that is now
somewhere else — the semantic projection carries that flag, so a stale one is a lie a reader can see. The
handle cached beside the session is refreshed whenever the session's hover is not the control it was
resolved for, so a move that reports no transition still returns the right control.

**Pixels, unconverted, on both sides — §9c's rule, not a second one.** `prism_tree_pointer_move` takes
the same client-area coordinate `prism_tree_pointer` does, in the space `prism_tree_layout_px` arranged,
which is the space `prism_control_rect` reports (§9b's rule extended). Nothing here re-introduces a cell
number: the seam's cell buffer stays blank for §9c's reason, and hover writes a semantic flag, never a
cell.

**What hover MOVES and what reads it.** The flag is `sem_state.hovered` — carried by the semantic
projection (so an agent/AT reader and a C# `SemanticResult` see it), read by `Tooltip`'s show/hide rule,
and read by the CELL render of `Button`. The pixel `paint` bodies of `Button` (and so TableView's cell
buttons), `Checkbox` and `RadioButton` vary on it: the face's lit stop (the indicator fill for the two
toggles) is mixed toward the theme's `hover` role by `PixelMetrics.hover_mix` (over 255; 64 in the presets;
`PrismPixelOptions.hover_mix` with `PRISM_PIXEL_OPT_METRICS`, 0 = off; the field is the first former `_pad2` byte,
new at ABI minor 7, which an older library ignores), pressed winning over hovered and a
disabled control showing none, so a hover transition's repaint (`painted = 1`) now changes pixels for those
controls. Other pixel bodies (list/tree/table rows, thumbs, text fields, menu rows) still repaint
identically (01M8QEP4J).

**`PrismPixelOptions` is versioned because it is a descriptor, not because it is big.** `struct_size`
first, `PrismRunOptions`' treatment (§10a): the library rejects a size it does not recognize, which is
what makes the palette, the box model and the font selection each able to gain a field later without
spending another major bump. It carries no pointer and no `size_t`, so its layout — and the `72` the
header states — is the same on 32- and 64-bit targets, and a caller's `struct_size` is comparable across
both. `prism_tree_layout_px` is RETAINED and implemented AS this call with a default-filled value, so
the preset form and the options form cannot drift into two behaviours.

**A caller's eight ROLE colors have to reach the palette, not just the role fields — which is the whole
subtlety.** A `paint` body does not read `PixelTheme`'s role fields: it asks `theme.color(token)` for a
cell `Color` and resolves THAT through `PixelTheme.resolveCell`, which sends every named color through
the 8-entry `palette` and consults the role fields only for `.default`. So overriding the role fields
alone changes the surface clear and reaches not one widget — a caller-supplied palette that looks
applied and is not. The crossing therefore remaps the eight tokens onto the eight distinct palette slots
(`role_cell`, comptime-pinned against `paletteIndex`) and fills those slots with the caller's colors,
which is what makes eight independently selectable roles expressible at all. Its one visible
consequence, stated in the header: under a caller palette the cell color VOCABULARY is the caller's
eight roles too, so a control given an explicit `prism_color` N resolves to `colors[N-1]`.

**Font crosses as a SELECTOR, not a struct, and that is forced.** A prism `FontMetrics` is three
function pointers plus a glyph table; it cannot cross a C boundary as data. What a caller can name is
which of the library's own faces to use (`enum prism_font`) plus an integer replication factor
(`font_scale` → `pixel_surface.scaledBitmapMetrics`, the metrics twin of `BitmapFont.scaled` that
`win32.zig`'s `odFontFor` already uses for an owner-draw island) — integer-only magnification, because a
1-bit bitmap face has no continuous size and resampling one is mush. The atlas face is deliberately not
selectable: it has per-glyph advances and is incompatible with the `CellAdapter` this seam builds
(`glyph_atlas.atlasMetrics`' own doc comment). The seam stores the resolved metrics on the tree and
feeds the SAME value to the pixel `LayoutContext` and to the `PixelSurface`, because a measure that
disagrees with the draw is a label laid out for a size it is not rendered at.

**`dpi` scales the BOX MODEL only, and says so.** `PixelMetrics.scaledFor(dpi)` rescales every length
per field, the way a DPI-aware `win32.zig` window does; the glyph size is `font_scale`'s job because
the bitmap face has no continuous size. A host doing DPI properly sets both. A caller therefore writes
ONE set of reference-DPI (96) numbers whatever the display.

**Validation happens BEFORE anything is written.** Struct size, unknown flag bits, both enum tags and
the font-scale range are all checked first; only then is the tree's theme/metrics/hover state touched.
A rejected options struct leaves a surface the host is already blitting exactly as it was, rather than
half-reconfigured — the same "stage, then commit" rule `_layout_px`'s buffer reallocation follows.

**What no test on this box reached, in §9c's own terms.** No window is opened here either, so the blit
and a host's real `WM_MOUSEMOVE` coordinates arriving at `prism_tree_pointer_move` are reasoned, never
observed; the same `01M2M8MF59` desktop sample is what would observe them. Everything below that — the
transition contract, the repaint it does and does not cause, the flag as the semantic projection reports
it, the palette/metrics/DPI/font reaching the painted surface, and every rejection — is asserted in
`cabi_test.zig` and `PixelSeamTests.cs`.

**The pointer stream (01M8QSBE5, `PRISM_ABI_MINOR` 3 → 4, additive: three exports and generated
vocabularies, nothing existing touched).** A WinForms/WPF/Avalonia host owns a mouse with buttons and a
wheel and could send only a finished click and a hover; buttons, capture and the wheel now cross as a
stream beside those two exports (`pointer-model.md` item 8).

`prism_tree_pointer_event(t, kind, x, y, button, buttons, mods, caps, n, &flags, &hit)` is
`PixelSession.pointerReported`, the same entry the browser host uses. `kind` is `enum prism_pointer_kind`
(move, down, up, leave, cancel, context: the platform's own request at a point), `button` `enum prism_pointer_button` (the one a down or up is for),
`buttons` the `PRISM_BUTTONS_*` mask the host says is held after the event, `mods` `PRISM_MOD_*`.
Coordinates are `int32_t` pixels in the `prism_tree_layout_px` space, negative or past the surface while a
control holds capture, clamped to a 24-bit magnitude. A `move` or `down` whose mask lacks a button the
router still holds is the up the host missed (released outside the window): it is delivered first, at the
new position, as a recovered up that ends the gesture and releases a capture (the control's `up` is
`synthetic`) but completes no click. `*out_flags` carries `PRISM_POINTER_HIT`, `_HOVER_CHANGED`, `_CONSUMED`
(suppress the platform default) and `_CAPTURED` (keep the platform's mouse capture); `*out_hit` (may be NULL)
is the control under the pointer, or the one a completed click landed on. `caps` gate what a click or a
drag does exactly as in `prism_tree_pointer`: they are passed per call and set on the session only around
it. Unlike a move, this export can run a handler, so it sits inside the `in_callback` bracket.

`prism_tree_pointer_wheel(t, x, y, dx, dy, unit, mods, &consumed)` offers the wheel from the hit outward;
`unit` is `enum prism_wheel_unit` (line and page deltas in 120ths, pixel deltas in surface pixels), and
`*consumed` is 0 at every scroller's limit so the host's page scrolls. `prism_tree_release_input(t)` is
`PixelSession.releaseInput`: a synthetic `up` to a capturing control, a `leave` to the hover, a synthetic
key `up` to each held key, for a host about to rebuild controls in place or one whose window lost a
capture it never reported.

Every tag and every reserved `buttons` or `mods` bit is validated before anything is routed
(`PRISM_ERR_ARG`, out-params untouched); all three exports are `PRISM_ERR_STATE` before the first
`prism_tree_layout_px`. A host uses `prism_tree_pointer` plus `prism_tree_pointer_move` or the stream,
never both within one gesture: the old pair has no buttons, so a press it routed is invisible to the
capture the stream's `up` expects. The separate-export argument above held while a move carried no
buttons; a stream that carries `buttons` and `mods` on every kind has one argument list, and a `caps`
that a move or wheel ignores is the one parameter that means nothing there, which the doc states rather
than splitting the stream into six exports. The enums are generated from `prism.PointerKind`,
`MouseButton`, `WheelUnit`, `MouseButtons` and `PointerFlags` (`tools/gen-cabi.zig`), and the C#
`PrismPointerKind`, `PrismPointerButton`, `PrismWheelUnit`, `PrismButtons` and `PrismPointerFlags` from the
same declarations; `PrismTree.PointerEvent` returns a `PointerResult` (flags and hit), `PointerWheel` a
bool, `ReleaseInput` nothing. Its `buttons` mask may be left out: the wrapper then tracks the held mask from the stream (a Down adds its button, an Up removes it, a Cancel, `ReleaseInput` and a blur clear it), so a Down, Move, Up sequence in default arguments is one drag and not a missed up on the first move. The mask is updated before a parked handler exception is rethrown, so a throwing handler leaves it current. `PointerDown`/`PointerMove` while a `PointerEvent` gesture holds a button throw `InvalidOperationException` rather than tracking both; `PointerDown` is a whole click with no end event, so a `PointerEvent` after it is allowed. No window is opened here, so a real host's mouse messages are reasoned, not
observed; delivery, capture, the missed up, the wheel and every rejection are asserted in `cabi_test.zig`
and `PixelSeamTests.cs`.

### 10. The semantic face crosses too

`prism_tree_semantic(tree, root, caps, n, buf, cap, &len)` serializes the cap-gated projection
through `SemanticWire`. A C# program written against prism gets the agent/AT tree for free; leaving
it out of the ABI would make the binding a worse prism than prism.

**It projects the forest.** The ABI has one layer per tree (§9a), so `prism_tree_semantic` always
projects `root` with `tree.overlay` floating above it (Enix's `semantic-ui.md` "What floats above the tree"):
each open entry follows the root's subtree behind a `layer` record, in stack order, the one
`prism_tree_key` routes to marked `keys`. There is no anchor argument on `prism_tree_overlay_push` or
`prism_contextmenu_open`: a C caller's rect is in the root's space (§9b), so its entry floats from the
root it is projected with, and a caller gates it the way it gates any control —
`prism_control_set_observe_cap` on the entry. Exposing an anchor would mean exposing the layout spaces
an anchor's rect is expressed in, which this ABI deliberately keeps to one. The library's own entries
name theirs: a cascade child floats from its parent menu, the Repl's popup from its Repl, so an
owner-only menu takes its open submenu with it out of a PUBLIC stream.

**A control's own current value is a typed wire property, general mechanism (01M28M28Q, Scott
2026-09-11).** Each `SemanticWire` event now also carries `Event.typed` (`core.SemanticValue`) — a
control's DECLARED value (a Calendar's selected date, a Stepper's current step) independent of the
`.edit`-restricted `Event.value` above (Enix's `semantic-embed.md`'s "The shape"). No new export: the ABI
already surfaces this generically as raw wire bytes (`SemWireReader` decodes `.typed` like any other
field), so a C# caller that hand-parses the stream (`PrismTree.Semantic`'s doc comment) reads it the
same way it reads `.name`/`.value`/`.verbs`.

**The stream carries its own format version** (01M28T85G). The per-event layout is positional, so a
field added to it is not additive to a reader that walks events by hand: an old walker reads the new
bytes as the next event's `kind` and misparses everything after (the `typed` field shipped as a
`PRISM_ABI_MINOR` bump and did exactly that to any such walker). So the stream names its layout in-band:
byte 0 is the flags bitset, byte 1 is `0x80 | PRISM_SEM_WIRE_VERSION` (`SemanticWire.WIRE_VERSION`), then
the events. A layout change bumps `PRISM_SEM_WIRE_VERSION`, and every reader FAILS CLOSED on a version it
does not know — it rejects the whole stream, never decodes it best-effort: `SemWireReader` sets
`bad_version` and yields no events (so a full-decode check such as the Enix compositor's `pos ==
len` rejects it too), and the C# `SemanticResult.WireVersion` is what a hand-parser checks before it
walks. A reader written before the version byte existed fails closed as well: it reads byte 1 as the
first event's `kind`, and the high bit is one no `EventKind` has ever had. Stream-layout changes are
therefore signaled in the stream, not by `PRISM_ABI_*`, which covers the exported symbols, signatures and
descriptor structs; the header states `PRISM_SEM_WIRE_VERSION` beside `PRISM_ABI_MAJOR`/`_MINOR`, and the
prism test build fails if any of the three disagree with the library (`cabi_test.zig`). Version 3 puts a disclosure's `expanded` in the state byte (bit 5: the node is a disclosure, bit 6: it is expanded; a byte with bit 6 and not 5, or bit 7, is malformed; TreeView branch rows). Version 2 is the
`layer` record — exactly `[kind = 4][flags]`, bit 0 `keys`, any other bit malformed — and the forest
grammar `streamWellFormed` enforces around it.

### 10a. Options structs are versioned; the loop can be ended programmatically

`PrismRunOptions` opens with `struct_size`, so a field can be added without an ABI break (the library
rejects an unknown size) — the treatment every descriptor struct a caller CONFIGURES with gets, which is
why §9d's `PrismPixelOptions` opens the same way rather than crossing as a bare struct. `prism_abi_version` packs major/minor so an additive release is expressible
and the C# side gates on both: the major must equal `NativeMethods.AbiMajor`, and the native minor must be at
least `NativeMethods.AbiMinor`, which `gen-cabi` emits into `NativeMethods.Generated.cs` from the header's
`PRISM_ABI_MINOR` (the generated declarations bind exports a lower minor lacks, so a mismatch is a
`PrismAbiException` at load, not an `EntryPointNotFoundException` at first use). `prism_tree_request_quit`
lets a program's own "Exit" end `run` — the terminal loop checks a flag each pass, native closes the
window — because a loop that only a keystroke can end is not a loop an application controls.

### 11. The C# package is the object model, not a P/Invoke dump

`bindings/csharp/`: `Prism` (the library: `PrismTree : IDisposable`, `Control` +
per-type wrappers, typed signals, `RunOptions`, `NativeLibrary` resolution via `PRISM_C_LIB` then
`NativeMethods.ProbePaths` then default probing), `Prism.Tests` (xunit, headless through §9),
`Prism.Sample` (one program, terminal on Linux / native on Windows — the `runapp_demo` thesis in
C#), `Prism.PackConsumer` (a consumer of the PACKAGE, §11a). Interop is `LibraryImport`
(source-generated; no runtime marshalling stubs), `net10.0`.

### 11a. The package's layout is the resolver's probe list, and its version is the ABI

The `Enix.Prism` NuGet package carries `Prism.dll` and both natives. Two rulings shape it, and both are
about a failure that is invisible until a consumer's first call:

**The layout is defined by what the resolver probes, not by convention.** `runtimes/<rid>/native/` is
also the NuGet convention, but the package does not ship there *because* it is the convention — it ships
there because that is the list `NativeMethods.ProbePaths` walks, and both ends assert it (`Prism.Tests`
from the resolver's side, `pack-test.sh` from the nupkg's). The .NET host's deps.json probing resolves
the same files, so the probe is not what makes a standard `dotnet build` consumer work; what it buys is
that the shipped layout is resolved by the binding itself rather than by host machinery the package does
not control, and that the two lists can be pinned to each other at all.

**A package cannot pair a `Prism.dll` and a native from different ABI majors.** §10a gates a *loaded*
library on major, which surfaces the mismatch as a `PrismAbiException` on the consumer's machine — too
late for something a build produced. So the pack step refuses to build such a package: it requires
`include/prism_c.h`'s `PRISM_ABI_MAJOR/MINOR`, `NativeMethods.AbiMajor` (the constant compiled into the
`Prism.dll` being packed), and a `PRISM_ABI_STAMP=<major>.<minor>` marker linked into each native binary
to agree. The stamp exists because the version has to be readable out of a `.dll` FILE: `prism_c.dll` is
cross-compiled for Windows and the Linux host that packs it cannot load it to ask `prism_abi_version()`.
It is also the only one of the three that is a property of the artifact rather than of the source tree,
which is exactly the drift that matters — a stale `zig-out/` from before a bump. The package VERSION is
then `MAJOR.MINOR.<patch>` from the same header, so a consumer's version range is an ABI range.

The natives are built by the Zig tree and packaged, never built by MSBuild and never committed: a pack
that shelled out to `zig` would make a package's contents depend on whatever `zig` was on PATH. Their
existence is therefore a precondition — a checked one, failing the pack with the exact build command,
not a silent one producing a package with a missing runtime.

### 12. The generator comes second, from one table

**Landed** (01M1SKSW98, 2026-09-05). `src/cabi/spec.zig` is the one table: one `ControlSpec` per
control the generator covers (`Type`, `kind_tag`, ctor args, setters, signal binds, callbacks).
`tools/gen-cabi.zig` walks it and emits FIVE artifacts: `src/cabi/generated.zig` (`Kind`, `Node` — the
`body` union grows one arm per control — and every per-control export), `include/prism_c.h` (the WHOLE
header), `bindings/csharp/Prism/Generated/NativeMethods.Generated.cs` (every P/Invoke declaration +
descriptor-mirror struct), `src/cabi/generated_test.zig` (a mechanical host-unit test per non-frozen
control: ctor non-NULL, a wrong-kind-handle check on every typed setter/bind/callback, each setter's
round trip observed via layout + `row_text`, each bind's bind-then-signal-set-repaints contract, each
callback's clean registration + real-change firing — 01M1ST89S), and
`bindings/csharp/Prism/Generated/Controls/*.cs` — one C# wrapper class per control (BUG-F, 01M1T2JKAH;
landed AFTER a review found the first four artifacts existed but this one didn't, despite this very
paragraph and the header preamble already claiming it did — the whole per-control class directory was
still 100% hand-written). The header is therefore a **committed, regenerated artifact** — `-femit-h` is
not used, because it cannot emit the C# half and the two must never drift. `zig build cabi-check` (wired
into `zig build test`) regenerates into a fresh build-system output directory and diffs byte-for-byte against
the five committed artifacts (the 5th, a whole DIRECTORY, is diffed file-by-file — a missing OR an extra
file is drift too), failing the build on any drift. It is a cached step that re-runs when the generator or any
committed artifact changes (each `Generated/Controls` file is a file input; `build.zig` has why); `zig build cabi-gen` regenerates in place after a
`spec.zig` edit. The FROZEN controls' hand-ported tests (the 20 that pre-dated the generator split, plus
a test per review fix) live in `src/cabi/cabi_test.zig` — covering the template-only exports no table row
describes; the generated tests cover a frozen control's table-described exports too (below) — and both
files are pulled into `cabi.zig`'s `test {}` block.

The 18 FROZEN controls (the five slice-1 controls, class B/D's 7 hand adapters, and the last 6 class-C
controls — see below): `spec.zig` marks each `frozen = true`, and the generator emits its Zig body /
header block / C# P/Invoke declarations / C# wrapper CLASS from a **stored verbatim template**
(`tools/frozen/<name>.{zig,h,cs,ctrl.cs}.txt`, `@embedFile`d) rather than deriving them mechanically —
their hand-tuned logic (Checkbox's built-in `.toggle` seeding, TextBlock's signal-aware `get_text`, the
child-parenting validation, TreeView's recursive flatten/rebuild, …) isn't expressible as a generic
setter/bind/callback row. `<name>.cs.txt` is ONLY the control's NativeMethods P/Invoke block;
`<name>.ctrl.cs.txt` is its whole wrapper CLASS (BUG-F) — two separate templates, since the former
splices into `NativeMethods.Generated.cs` and the latter becomes its own file under `Generated/Controls/`.
A template never declares a descriptor mirror: every `Prism<desc_name>` — a frozen control's included — is
emitted once, from its `items_struct` row in the table, and the template consumes it (the generator
refuses a template that declares one, and one `desc_name` carrying two field lists). Two copies of one
wire struct is exactly the drift this section exists to prevent, and the C# copy would not even collide:
a template's struct nests inside `NativeMethods` while the generated one is top-level, so the two would
marshal as distinct types of whatever layouts each happened to have.
**The vocabulary is derived too (01M970B9N).** Everything in the header and the C# binding that is a named number is formatted from
the Zig declaration it mirrors, never typed twice. `src/cabi/abi.zig` holds what only the ABI has (`Status`, `RunModeTag`,
`ThemeTag`, `FontTag`, the `PixelOpt` and `StateBit` flag sets, `MAX_ACTIONS`, `EVAL_OUT_CAP`, `ROW_NONE`, `PANE_FIT`, and the
capacities `TEXTINPUT_CAP`/`TEXTAREA_CAP`/`MAX_ACCORDION_SECTIONS`, which it reads off the controls' `buf` field and
`MAX_SECTIONS`); the rest comes from `prism` (`Verb`, `Role`, `Color`, `Orientation`, `ColorToken`, `Key`, `Mods`, the pointer
types, `MAX_SUBS`, `ID_MAX`, `MAX_EVENTS`, `MAX_GRID_TRACKS`, `MAX_OVERLAYS`, `CTX_MAX_SUB_ITEMS`, `SemanticWire`'s flags and
version). A flag set is enumerated once (`flagDefs`: a `packed struct`'s non-`_` fields at their bit offsets), and
`Mods.known_mask`/`Buttons.known_mask` are the same walk, so the ABI's "unknown bit" tests, the web host and the header
cannot disagree. The frozen templates (`header_preamble.h.txt`, `<name>.h.txt`) keep the prose and name each generated
line with a marker: `@@define PRISM_X  comment` and `@@enum prism_x` (a name the generator's tables do not carry is a
generator error). The C# half is `Generated/Controls/PrismAbi.cs` (the enums, `ControlState`, `SemanticFlags`, `Cap`,
`Limits`) plus the constants at the top of `NativeMethods.Generated.cs`, and `AbiMajor`/`AbiMinor` come from the preamble's
own `#define`s. `PRISM_ABI_MAJOR`/`MINOR` stay the one hand-bumped pair, checked against the library by `cabi_test.zig`.
`src/semantic/mirror_sink.zig` reads the page's `prism_web.js` and compares its `ROLES`, `KINDS`, `VERB`, record-tag, state
and flag tables with the Zig ones, so a new `Role` fails a host test until the page follows; and the `Key`, pointer `Kind`
and `Flags` ordinals are each pinned member by member (`key.zig`, `pointer.zig`), so an insertion fails a test instead of
renumbering the header.

Every other spec entry (`frozen = false`) is genuinely mechanical: the generator derives its
ctor/setter/bind/callback exports (Zig, header, AND the C# wrapper class) from the table alone, and a
spec naming a field or method the control doesn't have is a **compile error in the generator itself**
(`@hasField`/`@hasDecl` against `Type`), not a runtime surprise. Five mechanical entries
(Tag/PropertyGrid/CompletionPopup/StatusBar/Image) ALSO carry a hand export beside their table row (see
01M1SZMYSK's paragraph below); for these the generated C# class is `partial` and a hand-written
`bindings/csharp/Prism/Controls/<Name>.Extra.cs` (outside `Generated/`, so cabi-check never diffs it)
supplies that hand half — symmetric with `cabi.zig`'s own "hand export beside the mechanical entry"
convention on the Zig side.

**Coverage** (red-team 01M1SKSW1W's A=36/B=4/C=13/D=4 census, verified against source): all 36 class-A
controls are in the table (01M1SKSW98 landed 19 — the 5 frozen slice-1 controls plus 14 new class-A
mechanical ones chosen to cover every ctor/bind/callback SHAPE the vocabulary expresses; 01M1ST0DE landed
the remaining 17 — Badge, Tooltip, NumericUpDown, Pagination, DatePicker, Card, Expander, Popup,
DockPanel, UniformGrid, WrapPanel, Rebar, ToolBar, TileBox, Image, TimePicker, ColorPicker — the SAME
shapes with different field names, plus TimePicker/ColorPicker's two-value/enum-valued `on_change`,
which needed two new `CbKind` members: `u8_u8` (two `uint8_t`s, `prism_u8u8_fn`) and `u8_enum` (one
checked-tag `uint8_t`, `prism_u8enum_fn`) — PRISM_ABI_MINOR 1→2. 83→116 exports.

**01M1ST0DX landed 7 class-C descriptor-array controls** — ComboBox, CompletionPopup, StatusBar,
PropertyGrid, RichText, TabControl, Grid (kind_tags 36-42) — PRISM_ABI_MINOR 2→3, 116→130 exports.
Three new `ArgKind` members cover the shape class C needed and the mechanical table didn't express:
`items_str` — a `(const uint8_t* const* ptrs, const size_t* lens, size_t n)` triple, arena-copied via
`cabi.copyStrArray` into a tree-owned `[]const []const u8` (ComboBox's `items`, CompletionPopup's
`candidates`, StatusBar's `panes` — every current consumer's real ctor borrows a string array directly,
so no mutable-retained variant was needed yet). `items_struct` — a `(const Prism<desc_name>* items,
size_t n)` pair; the generator emits a `Prism<desc_name>` mirror struct (Zig `extern struct` in
`generated.zig`, a C `typedef struct` in the header, a `[StructLayout(Sequential)]` struct in
`NativeMethods.Generated.cs`) from a per-control `desc_fields` list, then converts each element
field-by-field into a real `CtorArg.target_ty` (`str` arena-copies, `u8_enum` checked-converts, `child`
parents via `cabi.parentOneChild` exactly like a scalar `.child` ctor arg, `u8`/`u16`/`u32`/`f32` pass
through) — covers PropertyGrid's `{name,value}` rows (`PropertyRow`), RichText's `{text,fg,bg}` runs
(`RichTextRun`), Grid's `{row,col}` placement (`GridPos`, a trivial field-for-field copy), and
TabControl's `{title,*Control}` pages (`TabPage`) — TabControl is modeled as ONE `items_struct` array
rather than parallel titles/children arrays (the reviewer's original hypothesis): `TabControl.init` takes
a single `[]const Page`, exactly what `items_struct` already produces generically, and a parallel-array
shape would need a bespoke zip step no other control needs. `items_track` — Grid's own escape hatch for
`Track = union(enum){fixed:u16, auto, star:u16}`: a tagged union isn't a plain field-list struct (an
`items_struct` target is always a **struct**), so it gets a small purpose-built kind with a hand
`cabi.trackFromDesc` conversion instead of stretching `items_struct`'s vocabulary — the wire mirror is
`PrismGridTrack{ uint8_t kind; uint16_t v; }` (kind: 0=fixed, 1=auto, 2=star).

A real defect surfaced by the mechanical bind-then-set test (not this wave's own code, but code this
wave's tests newly exercised): `ComboBox.selectedIndex()` read a bound `Signal(usize)`'s value with no
clamp, so a foreign caller (including across this very ABI) setting the signal out of `items.len`'s
range crashed `selectedText`'s `items[...]` read. Fixed to clamp exactly like `setIndex`'s own
direct-write path already did (`combo_box.zig`).

**01M1ST0DP/01M1ST0E4 (this wave) landed class B and class D** — TextInput/TextArea/Console/Repl (class
B) and RadioButton/RemotePane/ScrollViewer (class D), kind_tags 43-49 — as `frozen = true` entries (their
real ctor-arg shapes, or their real editing behavior, have no mechanical rendering at the time) whose real export
bodies are hand-written `tools/frozen/<name>.zig.txt` templates, exactly like the five slice-1 controls. `Tag.initClosable` (a
second ctor variant on the already-tabled `tag` entry) needed no new Kind — it is a hand export placed
directly in `cabi.zig` instead. This wave also landed a new callback typedef (`prism_str_fn`, a str-valued
on_change/on_submit: TextInput's on_change/on_submit, Console's on_submit) and two generic Node scratch
fields (`str_submit_cb`, and `void_cb`, since removed when TextArea took `prism_str_fn`) shared across the hand-adapted kinds — PRISM_ABI_MINOR 3→4, 130→178
exports.

**01M1SZMYSK landed the LAST 6 class-C controls** — Accordion, TreeView, List, TableView, Breadcrumb,
ContextMenu (kind_tags 50-55) — as `frozen = true` hand adapters, the same convention as class B/D,
rather than widening the mechanical vocabulary for shapes only 1-2 controls each would ever use.
Accordion's `[]Section` needs a MUTABLE, retained arena copy (`items_struct`'s own `.alloc()` already
produces mutable memory, so the real gap was `Accordion.init` storing `sec._accordion = &acc` against
its OWN by-value-return local — a confirmed dangling back-pointer, session-rag 20260626080253/080458 —
(`init` now leaves it null and every `children()` walk seats it; the adapter's fixup seats it at `node.body.accordion`'s real, stable address
once construction settles, so a verb before any layout works, mirroring `TreeItem.fixup()`'s established self-referential-pointer pattern)
plus a real `bool` ctor arg (no `ArgKind` converts a wire `uint8_t` into one). TreeView/List/TableView all
need an ALLOCATOR at construction (`tree.arena.allocator()`); TreeView's wire shape is the flattened
pre-order, depth-tagged `PrismTreeNodeDesc` array (the same shape the native `.tree` projection already
uses), rebuilt into the real recursive tree by a depth-stack parse — `has_children` is never sent, it's
implicit in the depth sequence. Breadcrumb/ContextMenu need a per-item fn-pointer+cap descriptor, landed
as the new `prism_index_fn` (c-abi.md §4) — Breadcrumb has no on_keystroke/on_pointer/widget of its own, so the
host drives activation (`prism_breadcrumb_activate`: `Breadcrumb.activate`, cap-checked, the same path its semantic invoke stubs take; it fires `on_invoke` through the control's `on_navigate`); ContextMenu
needs a real per-item ctx-only action (`menu.MenuItem.action` has no `*Control` param at all), so each
item gets its own small arena-allocated `{node, index}` record (`cabi.IdxCtx`) and a dedicated trampoline.
TableView's columns/rows land (a flat row-major cell array, `items_n = rows_n * cols_n`); its
control-column cell buttons were filed out of that wave as a per-CELL, not just per-item, surface and
landed later as §4b (`prism_cell_fn` + the `buttons` ctor parameter, 01M28J533). ContextMenu shipped top
level only; its cascade is §9b.
Repl's `on_eval` landed via a NEW convention, `prism_eval_fn` — the first callback in this ABI to RETURN
data: the C callback writes its result into a
tree-owned scratch buffer (`PRISM_EVAL_OUT_CAP` = 4096 bytes) the trampoline supplies, reporting bytes
written (mirrors `prism_tree_row_text`'s "needed vs fit" split rather than allocating across the
boundary). CompletionPopup's `on_accept` (ctx-first, no `*Control` — unlike every other shape here)
reuses `prism_str_fn`'s wire type via a dedicated ctx-first trampoline rather than inventing a new
typedef for one consumer. StatusBar's `initWidths` (`prism_statusbar_new_widths`; its widths are abstract layout units scaled like `Grid.Track.fixed`, not pixels, and `PRISM_PANE_FIT` = 0xFFFF fits a pane to its text — 01M8W93NC) and PropertyGrid's `selected`/`on_commit` (the latter
via the new `prism_index_str_fn`) landed as hand exports beside their already-mechanical entries, exactly
like `Tag.initClosable`. **A second, SEPARATE dangling-self-pointer bug surfaced building ContextMenu**:
its own `buildSemNodes` populates `sem_nodes`/`sem_kids`/`sem_actions`/`sem_names` entirely
self-referentially (`sem_kids[i] = &self.sem_nodes[i]`) against whatever address `self` held at `init`
time — the SAME class of bug as Accordion's, just not previously caught because nothing had walked
ContextMenu's semantic children after a by-value move until this wave. Confirmed via a REAL crash (a
segfault reading 0xaa-poisoned memory) that appeared ONLY when a second control shared the tree/arena
(reliably: ContextMenu + TableView) — first patched by re-invoking the build once the value settled at its
final, tree-owned address, then closed at the source: the menu derives that wiring at whatever address it
is walked at, so no caller has a fix-up to remember (`context_menu.zig`, 01M28T85G). PRISM_ABI_MINOR 4→5, 178→207
exports. 56 controls total in `spec.zig`'s table.

Two BUGs found by a review of the landed slice (01M1SQ5S3P) became TEMPLATE rules, not one-off patches:
every bind/unbind shim invalidates at its declared level immediately (a bind after layout must repaint,
not wait for an unrelated change — BUG-3), and every setter with a `guard_bind_field` refuses
(`PRISM_ERR_STATE`) while that field is bound rather than being silently shadowed by the signal (R5).

**A second batch review (01M1T2JKAH) found 5 more, all fixed at the generator/shared-machinery level so
every current AND future control inherits the fix:** every generated `bind_<field>` (+ frozen
`textblock.zig.txt`) unconditionally unsubscribed the OLD signal even when it was the SAME signal being
re-bound — `trySubscribe` is idempotent (no new entry when already subscribed), so a same-signal rebind
left the control PRISM_OK but subscribed to nothing (BUG-C; fixed: only unsubscribe when the old signal
differs from the new one). A ctor with more than one child-bearing arg validated-and-mutated each arg IN
TURN, so a later arg's bad handle left an earlier arg's children stuck `parented = true` forever, with no
per-control free to undo it (BUG-E; fixed: `emitZigCtor` now runs a validate-only PASS 0 over every
child-bearing arg — `cabi.checkChild`/`checkChildSeen` — before any of them commits). Grid's
`prism_grid_new` never checked `placement_n == children_n` (a `for` over unequal multi-object slices
panics at the next layout — BUG-A; fixed via a general `CtorArg.parallel_to` field any future parallel-
array pair can use) nor rejected more than `MAX_GRID_TRACKS` (16) columns/rows (OOB writes into Grid's
fixed `col_px`/`row_px` — BUG-B; fixed, `PRISM_MAX_GRID_TRACKS` now in the header). `cabi.copyStrArray`
`.?`-panicked on a NULL individual `ptrs[i]` with `lens[i] > 0`, contradicting its own doc's "treated as
an empty string" — fixed to match the doc (BUG-D). Also fixed alongside these: `parentChildren` now
rejects the SAME handle appearing twice in one children array (would otherwise double-arrange).

Later shape work (01M970B9J). The table now also carries what had been hand lists in the generator:
`Bind.unbind_method` (the control's own detach method, checked with `@hasDecl`; default `unbind`; the per-field controls name `unbind<Field>`, and a bind/guard/`below_field` path may be dotted, `idx.b.sig`), `ControlSpec.cs_class`
(a frozen control typed at a generic instantiation names its C# class), and the frozen template files are embedded by
the table's own names. A `u8_enum` callback's enum type is read off the field's function type (`cabi.CallbackEnum`),
so the table does not name it. `parallel_to` requires a fallible ctor (the control's `init` is what enforces the count
match, and nothing else would). A refusable ctor (an error-union `init`: Grid) builds its arrays in a scratch arena,
validates, and only then copies them into the tree arena, so a refusal leaves the arena untouched. `signal.tryBindOptional`
is the one inbound rebind (subscribe the new signal first; the same signal re-bound stays subscribed), `cabi.bindOutbound` the
one outbound bind, `cabi.routeOwnKey` the one `prism_<ctrl>_key`. Every checked enum conversion is `std.enums.fromInt`.
The tests share `src/cabi/test_support.zig` (`tree`, `rows`, `rowsContain`, `strArray`), which `generated_test.zig` imports.

**01M1TT636 (ruled 2026-09-11) closed the (NULL, 0) rule's one remaining gap**: `prism_textblock_get_text`
was the sole exception the preamble carved out by name (its frozen slice-1 body predates the rule) —
applied now, so the rule is uniform across every OUT string in the ABI with no per-binding special case.
PRISM_ABI_MINOR 5→6 — a behavior change within 1.x, not an export count change (still 207 exports),
recorded because a caller could observe the old non-NULL-for-empty pointer. `frozen/textblock.zig.txt`'s
`get_text` and the preamble's own conventions block both changed; the C# wrapper needed no change (it
already branches on `len == 0` before ever touching `ptr` — `TextBlock.cs`'s `Text` getter).

**The generated tests cover all 18 FROZEN entries too** (01M1TT63E, 01M28HAJA). A frozen entry's export
BODY stays a stored template (never derived), but its `ctor`/`setters`/`binds`/`callbacks` describe that
template's real exports exactly, so `emitTests` runs the same ctor-non-NULL, wrong-kind, setter
round-trip, bind-repaint, cross-tree-signal and callback tests against the hand-written code. The
description cannot silently drift: the ctor test calls the template's `prism_<name>_new` with one
argument per `ctor` row, so a row that disagrees with the real signature fails to compile. Three
`ArgKind` members — `usize` (TableView's `rows_n`), `signal` (a `PrismSignal*` of `signal_kind`) and
`caps` (a `const uint16_t* caps, size_t n` set) — describe TableView/RadioButton/RemotePane's frozen
ctors exactly (01M28HAJA); **01M28T65K landed their MECHANICAL rendering** across all four derived
artifacts (`emitZigCtor`/`emitHeaderProto`/`emitNativeMethodsDecl`/`emitCsCtorAndCreate`) so a FUTURE
non-frozen entry can use them too — `usize` passes through bare (the ABI is either 32-bit-Enix or the
`x86_64-windows-gnu` cross-build; `size_t`/`nuint` are correct on both, so no width decision was needed);
`caps` arena-dupes into an untyped `.{ .held = copy }` literal (a tree-owned, set-once copy, like
RemotePane's); `signal` validates (signalOf/kind/same-tree — BUG-1, 01M1TAHM6C's ctor-time twin) BEFORE
construction and calls `trySubscribe(&b.control, signal_level)` (a new required
`CtorArg.signal_level`, mirroring `Bind.level`) right AFTER the Node reaches its stable arena address —
the earliest point a subscription can name a real, permanent `&control` — with a `PRISM_ERR_FULL` status
and an unsubscribe rollback if the following `tree.node_list.append` OOMs. That `b` is the §2 idiom, not
a local convenience: the constructor has just WRITTEN the body, so `const b = node.bodyOf(.<name>).?`
re-states the already-known tag as a proven pointer. **The generator emits ONE narrowing idiom, with no
exception for the path it hand-writes** — an emitted `&node.body.<name>.control` would compile and would
be the last unproven tagged-union access in the C layer, costing a whole-union copy per touch in Debug
exactly as §2 describes (01M2F8E5X; the frozen ctors — radiobutton.zig.txt, contextmenu.zig.txt — took
the same bind in 01M2F31M8, and a generator that disagreed with its own templates is the divergence this
closes). A ctor arg literally named `b` would shadow the bind, so the table refuses one at generate time. No explicit teardown is ever
emitted: this ABI has no per-control destroy (only whole-tree `prism_tree_destroy`, freeing every
Node/SignalNode it owns in one arena together), so a ctor-time subscriber and its signal always share
one tree and die in the same instant — the same-tree check is what makes that atomic co-ownership hold,
since it is the only way one could otherwise outlive the other in this ABI. RadioButton's frozen `group`
still cannot convert to mechanical: `RadioButton.init` only STORES the pointer (real subscription is the
separate, error-returning `bindGroup`, which the ABI does not call), which is a DIFFERENT contract than
`.signal`'s ctor-time-subscribe — not a rendering gap. No control in `specs` uses `.signal`/`.caps`/
`.usize` on a mechanical entry yet, so `cabi-check`'s own byte-diff never reaches this code; `gen-cabi.zig`
carries its own host-unit tests (`zig build test`) that call the four emitters directly against a
synthetic `ControlSpec`, so the rendering still has a test that goes red on a regression. A table row
describes only what fits its shape: a `Callback` is a control FIELD a
trampoline writes (Breadcrumb/ContextMenu's `on_invoke` registers the Node's own `idx_cb` instead); a
`Setter` sets a value (Accordion's `toggle`, the `key`/`move`/`open` exports are actions). Those
template-only exports keep their hand coverage in `cabi_test.zig`.

**A value that only recolors is observed through the semantic face.** `row_text` reads glyphs, never
color, so a setter/bind whose visible effect is an accent recolor (List/TreeView/TableView's selected
row; Calendar's day; Stepper's step) cannot pass a before/after row diff, and `painted == 1` alone proves
subscribe+invalidate, not that the NEW value rendered. `ControlSpec.observe` records which read-back
proves it: `selected_row` — exactly one direct semantic child carries `state.selected` and it is the
changed index; `typed_value` — the control's own typed `core.SemanticValue` (01M28M28Q) moved to the
changed value. Landing counts/dates: `CHANGELOG.md`.

### 9e. The pixel seam's keyboard, and Image pixels (01M8QEP4D)

`PRISM_ABI_MINOR` 2 → 3, additive: four exports and three generated vocabularies, nothing existing
touched. A WinForms/WPF/Avalonia host owns a keyboard with key-up events and `prism_tree_key` has nowhere
to take them; and a host that draws its own picture has nowhere to put it.

**A physical key edge, not a character.** `prism_tree_key_edge(t, key, action, mods, &consumed)` is
`PixelSession.keyEdge`: `key` names the key by US-layout legend (`enum prism_key`), `action` is down /
repeat / up, `mods` a `PRISM_MOD_*` bit set. `*consumed` is 1 iff a recipient took the edge, and the host
then sends no `prism_tree_key` for that press. Tab and Shift-Tab reach only a control that asked for Tab,
so an edge consumer cannot trap focus. The pairing table guarantees every consumed down its up (a replaced,
re-downed or blurred key gets a synthetic up), so a consumer is never left holding a key.
`prism_tree_host_focus(t, focused)` is `hostFocus`: losing focus releases every held key and the pointer,
because a host that lost focus will never see the matching ups. Both are `PRISM_ERR_STATE` before the
first `prism_tree_layout_px`, and both sit inside the `in_callback` bracket, since an edge handler may run
a bound C callback. The session's focus ring is the tree's own, so an edge goes to the control
`prism_tree_set_focus` focused, the one `prism_tree_key` would reach.

**The header cannot drift from the library.** `enum prism_key` (constants `PRISM_KEYCODE_*`, distinct from
`PRISM_CHORD`'s keycode as well, §9j), `enum prism_key_action` and `PRISM_MOD_*` are generated from
`prism.Key`, `KeyAction` and `Mods` by `tools/gen-cabi.zig`; the C# `PrismKey`, `PrismKeyAction` and
`PrismMods` are generated from the same declarations (`Generated/Controls/PrismKey.cs`). `key`, `action`
and `mods` cross as `uint8_t` and are check-converted (§5): an unknown tag or an unknown mod bit is
`PRISM_ERR_ARG` and nothing is routed. Ordinals are append-only in the library, which is what makes the
numbers a wire format.

**Image pixels are borrowed.** `prism_image_set_pixels(img, pixels, len, w, h)` takes `len` `uint32_t`
(0x00RRGGBB, row-major) and calls `Image.bindPixelSlice`. The stated `len` is an argument because a C
pointer carries no length, and it is what lets the library refuse `w * h > len` (`PRISM_ERR_ARG`, as for a
zero extent or a pointer not 4-byte aligned, leaving the previous source) instead of reading past a short
buffer. The buffer is not copied, the cost §9c refuses for `prism_tree_pixels`: it must stay valid and
unmoved until the next `set` or `prism_image_clear_pixels` on that image, or the tree's destroy.
Rewriting it in place does not repaint; calling `set` again with the same pointer does. The C# `Image.
BindPixels(uint[], w, h)` pins the array and returns a `PinnedPixels` whose `Dispose` unbinds and unpins
(and is safe after the tree is disposed); a later bind or `ClearPixels` releases the earlier pin itself, and the tree's `Dispose` releases every pin still held.

### 9f. Word wrap (01M8SDEFG)

`PRISM_ABI_MINOR` 4 → 5, additive: `prism_textblock_set_wrap(c, on)` and `prism_richtext_set_wrap(c, on)`, nothing
existing touched. `on` is a `uint8_t` (0 = one clipped row, the default; nonzero = word-wrap to the arranged
width); both go through the control's `setWrap`, so a change invalidates measure and the next layout sees the
new height. RichText's is a mechanical entry (a new `SetterKind.flag`, which the generated round trip checks as
painted-only because a layout flag changes no glyph on its own; the `.u8` kind, TimePicker's hour and minute, is
checked by a rendered snapshot diff); TextBlock's is hand-written in its frozen
template. C#: write-only `TextBlock.Wrap` / `RichText.Wrap` (`bool`). Pinned by `cabi_test.zig` (rows rendered
before, with and after wrap) and `Prism.Tests/WrapTests.cs`.

### 9g. The OS clipboard (01M8X8EN5)

`PRISM_ABI_MINOR` 5 → 6, additive: `prism_clipboard_set_text(text, len)`, nothing existing touched. It is
`prism.clipboard.setText` (rendering-projections.md "Host services"), so it is process-wide, not a method of a tree,
and it works only while a loop is running, from a callback on the run thread (§8): the loop installs the host's
clipboard for its life. Statuses: `PRISM_OK`; `PRISM_ERR_UNSUPPORTED` (no running host has one: not running, a headless
or pixel seam); `PRISM_ERR_ARG` (not UTF-8); `PRISM_ERR_IO` (the host has one and the write failed); `PRISM_ERR_NULL`
(`text` NULL with `len` > 0). `PRISM_OK` does not say whether anything confirmed the write: a terminal's OSC 52 and the
browser's async write are requests nothing can confirm (`prism.clipboard.Result.sent`), a native clipboard's is
(`.ok`). `PRISM_ABI_MINOR` 10 → 11, additive: `prism_clipboard_set_text_ex(text, len, out_sent)` is the same call
with a `uint8_t*` (optional) that gets 1 for a sent-only OK and 0 for a confirmed one or any failure; the original call
still answers `PRISM_OK` for both, so an ABI-4.10 caller is unchanged. C#: `PrismTree.SetClipboardText(string) ->
ClipboardResult` (`Ok`, `Unsupported`, `Failed`, `Sent`, the last appended so existing ordinals hold). The embedding mode (§9c) has no loop of ours and so never has a clipboard: the host that owns the window
owns the clipboard. Pinned by `cabi_test.zig` (a fake host: each status, arguments checked before the host) and
`Prism.Tests/ClipboardTests.cs` (no host: `Unsupported`, not an exception).

### 9h. The context request (01M8XMBKFP)

`PRISM_ABI_MINOR` 6 → 7, additive: `prism_tableview_on_context(c, fn)` with `prism_row_context_fn(control, row, x, y,
user)` and `PRISM_ROW_NONE` (`UINT32_MAX`). `row` is the data row (as `prism_cell_fn`'s, never a display position) or
`PRISM_ROW_NONE` for the header, the blank area below the rows or an empty table; the table has moved its row cursor
to a row before the call. `x`, `y` are a point in the root's layout space, shown geometry applied, which
`prism_contextmenu_open` takes unchanged: the callback opens the menu, the library never does. A NULL `fn` clears the
hook, and with none set the request is not taken, so the platform keeps its default. The library hook is
`cabi.tableContextTrampoline`, installed while a `fn` is set; it reads the node's `row_context_cb` slot at fire time,
so re-registering needs no reinstall. It runs inside the `in_callback` bracket, so it cannot re-enter `destroy`/`run`.

Two existing inputs became valid at this minor with no symbol of their own:
- `prism_tree_pointer_event` kind 5 (`PRISM_POINTER_KIND_CONTEXT`), for a host whose toolkit reports the context
  gesture itself (a WM_CONTEXTMENU, a DOM `contextmenu`). It must then turn synthesis off, or one gesture is two
  requests. The session's router synthesizes by default: an unconsumed secondary `down` released over what it hit is
  one `context` at the release point. A host that forwards only the buttons sends no kind 5 and gets the request
  from the router. The native Win32 window and the browser host turn synthesis off (their platform reports it);
  the terminal loop and the desktop host leave it on, and a C host chooses (below).
- The context-request chord through `prism_tree_key` (the Menu key, `PRISM_CHORD(PRISM_KEYCODE_CONTEXT_MENU, 0)`, or Shift+F10; §9j). The ring and the
  focused control's `on_keystroke` see it first; declined, it is a keyboard request (`prism.keyboardContextRequest`)
  from the focused control outward, `hit` null, at the focused control's shown bottom-left, so a table's hook gets
  the cursor row's data row and a point just under that row.

`PRISM_ABI_MINOR` 7 → 8, additive: `prism_tree_set_context_synthesis(t, on)` is that switch. `on` nonzero (the
default) keeps the router's synthesis; 0 turns it off, for a host that sends kind 5 and still forwards the secondary
button's edges (a WinForms host has `MouseDown`/`MouseUp` and `ContextMenu` events for one right-click), so one
gesture is one request. It is a tree setting, held across every later `prism_tree_layout_px` and settable before the
first, so a host sets it once. `PRISM_ERR_NULL` for a NULL tree. C#: `PrismTree.SetContextSynthesis(bool)`.

`PRISM_ABI_MINOR` 8 → 9 (major 4), a behavior change with no new symbol (the 5 → 6 precedent; 01M8Y1HC6): `prism_tree_key` routes
an arrow through `FocusRing.handleArrow`. The focused control's `on_keystroke` is offered it and its answer is the claim; a
declined arrow is kept by a text control (Left/Right, and Up/Down for a TextArea), else it moves focus (Up/Left back,
Down/Right forward), and `*consumed` is 1 for all three, 0 only on an empty ring. It used to answer 0 for an arrow
nobody took and never moved focus. `prism_tree_run`'s `PrismRunOptions.raw_arrows` is passed to the loop's
`raw_arrows` ("an arrow never moves focus"); the hook that offered the arrow to the control is gone, so it is offered once,
and a declined arrow no longer moves focus under it.

`PRISM_ABI_MINOR` 1 → 2 of major 5 (01M9VBGEE), a behavior change with no new symbol (the 5 → 6 precedent):
- Arrows never move focus between controls (Tab and Shift+Tab only). `*consumed` is 1 for a claimed arrow (a text caret, a
  radio group's move) and 0 for one nobody keeps, so a declined arrow is the host's to use. A radio group is one Tab stop. A radio group is named by naming the container that holds its radios (`prism_control_set_name`; `Control.Name` in C#) or by framing them in a GroupBox, whose title is then the name.
- `prism_contextmenu_open` no longer highlights row 0: a pointer open starts with nothing highlighted, so `prism_contextmenu_activate`
  right after it fires nothing and `prism_contextmenu_open_submenu` answers `PRISM_ERR_STATE` until a row is highlighted
  (`prism_contextmenu_move`). A menu opened from a keyboard row-context request still opens on its first item: `prism_contextmenu_open`
  called from inside `prism_tableview_on_context` / `prism_treeview_on_context`'s callback carries that request's source, so a
  Menu-key or Shift+F10 request highlights the first item and a pointer request none (no new symbol).
- `prism_toolbar_new`'s children are one Tab stop, with Left/Right moving among them.

C#: `TableView.Context` (`row` an `int?`, null for `PRISM_ROW_NONE`), beside `ContextMenu.Open(x, y)`;
`Prism.Sample`'s row menu is a "Copy ID" row calling `PrismTree.SetClipboardText` (§9g). Pinned by `cabi_test.zig`
and `Prism.Tests`.

Also at `PRISM_ABI_MINOR` 11 (01M93RDVZ), additive: `prism_treeview_on_context(c, fn)`, the TreeView twin, with the same
`prism_row_context_fn`. `row` is the VISIBLE row (the index `prism_treeview_set_cursor` takes) or `PRISM_ROW_NONE` for
the blank area below the rows or an empty tree; the tree has moved its cursor to the row first, and nothing expands.
C#: `TreeView.Context` (`row` an `int?`).

`PRISM_ABI_MINOR` 2 → 3 of major 5 (01M9VDHAT), additive: `prism_list_on_context(c, fn)`, List's twin, with the same
`prism_row_context_fn`. `row` is the row index (a right-clicked row is selected first) or `PRISM_ROW_NONE` for the frame,
the blank area below the rows, or a keyboard request with nothing selected. Like the table's and tree's, the callback
carries the request's source, so `prism_contextmenu_open` called from inside it opens on the first item for a Menu-key
or Shift+F10 request and on none for a pointer one. C#: `List.Context` (`row` an `int?`). Pinned by `cabi_test.zig` and
`ListContextTests`.

Also in the 5.3 batch, a behavior change with no new symbol (01M9V871CY): `prism_tree_key` runs the access-key step after the
overlay and before the arrow rule. An Alt chord with a letter or digit (Shift allowed, no Ctrl or Meta) is offered to the focused
control first, then to the control tree it sits in: a visible control whose `Control.mnemonics` is on and whose label marks that
letter (`&S`) takes focus and acts (several matches cycle focus and act on none). `*consumed` is 1 when either took it and 0 when
nobody did, so a host may leave the chord to its platform. The labelled kinds (Button, Checkbox, RadioButton, GroupBox, Expander,
Accordion, TabControl, and a ToolBar's buttons) carry the label face; every other kind answers 0 until `prism_control_set_mnemonics` turns it on
(§9k).

Also in the 5.3 batch (01M9V871P, Y1), no new symbol: the colour enum (`enum prism_color`, every `u8_enum` colour argument and `prism_*_set_fg` / `_set_bg`) now accepts 9 to 16, the host-role colours `PRISM_COLOR_SYS_ACCENT`, `_SYS_DANGER`, `_SYS_HOVER`, `_SYS_BORDER`, `_SYS_BEVEL_LIGHT`, `_SYS_BEVEL_DARK`, `_SYS_BG`, `_SYS_FG` (appended: 0 to 8 unchanged; 17 and up are still `PRISM_ERR_ARG`). `_SYS_BG` and `_SYS_FG` are the host's background and foreground as explicit roles (what `theme.system` holds, so a `PRISM_THEME_SYSTEM` scope inside a fixed theme paints the host's colours); on a terminal both are the default colours. They mean "the host's colour for this role" (`theme.system`): a terminal run draws them in its own colours (accent yellow, danger red, hover cyan, border the default foreground, bevel light white, bevel dark black), a pixel surface from the built-in classic light set until the host reports its own (Y2: `prism_tree_set_system_colors`). C#: `Color.SysAccent` to `Color.SysFg`. `prism_color` is not `prism_color_token`: `PrismPixelOptions.colors` stays 8 entries.

Also in the 5.3 batch, a behavior change with no new symbol: `prism_tree_run` passes no theme, and a null theme is now the system theme, not `theme.default` (black on green): `PRISM_MODE_TERMINAL` runs in the terminal's own colours (`theme.system`), `PRISM_MODE_WINDOW` in the host's colours with the native look (`theme.system_native`), `PRISM_MODE_NATIVE` in the OS's colours (`theme.system`). A host that wants the black / green identity picks it on the pixel seam (`PRISM_THEME_DEFAULT`) or scopes a subtree with `prism_themed_new`.

Also in the 5.3 batch, a behavior change with no new symbol (F3): a row-style callback (`prism_control_on_row_style`) runs while the tree draws, so every export that frees or replaces what the draw is walking (`prism_tree_layout`, `_layout_px`, `_layout_px_opts`, `_frame`, `_frame_px`, `_set_focus`, `prism_tree_destroy`) or rewrites what it reads (`prism_tree_set_system_colors`) answers `PRISM_ERR_STATE` and does nothing while one is on the stack. C#: the matching `PrismTree` methods throw `PrismException` with `PrismStatus.State` from inside a `RowStyle` callback, before touching native or managed state.

### 9i. The desktop window (01M8XMCPN)

`PRISM_ABI_MINOR` 9 → 10, a behavior change with no new symbol: `prism_tree_run` with `PRISM_MODE_WINDOW` opens a pixel
window over wgz (`desktop-host.md`) in a library built with `-Ddesktop=wgz`, on a target wgz has a window for (Windows,
and Linux on X11, where no `DISPLAY` or an X server that refuses the connection is `error.NoWindowSystem`, so
`PRISM_ERR_UNSUPPORTED`; a window with no Vulkan surface behind it is `error.GraphicsUnavailable`, a plain failure). `width` by `height` are the first client size in cells at the face's cell size (a zero is `PRISM_ERR_ARG`, as
for native), times the window's scale; `title` is the window title; the run ends when the window is closed or
`prism_tree_request_quit` is called. Every callback, `on_tick` included, fires on the thread that entered `prism_tree_run`
(§8): the library's window thread pumps messages and calls nothing of the caller's. A library built without the option
answers `PRISM_ERR_UNSUPPORTED` for the mode, as before, and so does one built with it for a target that has no wgz
window. This is the mode where prism owns the window and the loop (§9c's first two modes); a host that owns its window
uses the pixel seam. `PrismRunOptions` is unchanged.

### 9j. Keystrokes are typed (major 5, 01M970B84)

`PRISM_ABI_MAJOR` 4 → 5, minor 0. Major 5 carries the keystroke wire form below and these other semantic tightenings, which
the `PRISM_ABI_MAJOR` comment in the header repeats: an out-of-range `prism_treeview_set_cursor`, `prism_tableview_set_row_cursor`
and `prism_tableview_click_header` is `PRISM_ERR_ARG` (it clamped or ignored); `prism_control_set_state` with a bit beyond
`DISABLED|CHECKED|SELECTED|HOVERED` is `PRISM_ERR_ARG` (it was masked; `HOVERED` is known and kept, not settable);
`PrismPixelOptions.bevel_depth` above 1 is `PRISM_ERR_ARG`; and a NULL pointer with a count is `PRISM_ERR_NULL` everywhere
(§7, 01M970B8B), where some exports read it as empty. A caller that passed one of those and relied on the old answer sees
a status now. `key` in `prism_tree_key`, `prism_repl_key`, `prism_treeview_key` and
`prism_tableview_key` stays a `uint32_t` and is now the wire form of `prism.Keystroke` (keystrokes 1/11): bit 31
clear is a text scalar, bit 31 set is a chord (bits 0..7 an `enum prism_key` ordinal, bits 8..11 `PRISM_MOD_*`, bits
12..30 zero). Before it the integer was the `u21` stream, in which commands were C0 codes and Private Use
sentinels, so text with the value U+F004 moved a caret. Now text is never a command: a scalar is inserted or
matched as a character whatever its value, and a command is a chord.

**Why a major.** No signature changed, but the meaning of every command value did: an old caller's `0x0D` (Enter)
is a control scalar and `PRISM_ERR_ARG`, its `0xF002` (Up) is the text U+F002. That is the major-2 precedent
("the break is SEMANTIC"), and it is why an old caller fails visibly (`PRISM_ERR_ARG` for a C0 code) or inserts
text (a Private Use code) and never runs a silent command. The header, the library, the generated files and
the C# `AbiMajor` move in one commit (§11a).

**The header.** `PRISM_KEY_*` is gone. `PRISM_KEYSTROKE_CHORD` and `PRISM_CHORD(keycode, mods)` build a chord
over the generated `PRISM_KEYCODE_*` and `PRISM_MOD_*` (§9e), so the header carries no hand-written key table.
Shift-Tab is `PRISM_CHORD(PRISM_KEYCODE_TAB, PRISM_MOD_SHIFT)`; Space is the text `0x20`;
`PRISM_KEYCODE_NUMPAD_ENTER` means Enter; a modifier or lock key, an unknown ordinal or a reserved bit is
`PRISM_ERR_ARG`.

**C#.** `PrismTree.SendKey(uint)` and the three control `SendKey`s keep their signatures. The static `Key`
constants are chords over `PrismKey`/`PrismMods`, `Key.Chord(key, mods)` builds any other, and a character is
still passed as itself. `NativeMethods.AbiMajor` is 5.

**Also removed in major 5 (01M972P6H).** `prism_textinput_set_multiline` and C# `TextInput.Multiline`: a TextInput is
single-line. A caller that set it creates a `TextArea` instead (`prism_textarea_new`; the Delete key, Ctrl+A and the
shared clipboard slot are the TextInput's too). No version number moves for it: it rides major 5.

**TextArea in major 5 (01M972P6R).** The TextArea is one contiguous `'\n'`-separated buffer of `PRISM_TEXTAREA_CAP` (4096)
bytes; capacity is bytes, not lines. `prism_textarea_set_text` is `PRISM_ERR_ARG` only when `len > PRISM_TEXTAREA_CAP`
(nothing changes; there are no line limits). `prism_textarea_get_text` borrows the live buffer, valid until the next
mutation of this control (TextInput's contract; it used to be rebuilt per call). `prism_textarea_on_change` takes
`prism_str_fn` (was `prism_action_fn`) and fires on every change with the text. `prism_textarea_append_line(c, ptr,
len)` is new: the log append, which drops the oldest lines until the new one fits (a line over the capacity is cut at a
character boundary) and fires `on_change` once. `prism_textarea_set_read_only` also repaints, and a read-only TextArea now
refuses edits on the software faces too. The generic Node scratch field `void_cb` and `cabi.onVoidChangeTrampoline`
are gone (TextArea was the only user). C#: `TextArea : IStrChanged` with `event Action<TextArea, string> Changed` and
`AppendLine(string)`; the `Text` setter throws `PRISM_ERR_ARG` for text over 4096 UTF-8 bytes. No version number moves
for any of it.

### 9j-i. Composition (preedit) on the pixel seam (major 5, minor 1, 01M972P74)

A host that presents prism's pixels in its own window owns the platform IME. Three additive exports (`PRISM_ABI_MINOR` 0 → 1) let it place the candidate window and hand prism the composition to draw:

- `prism_tree_preedit(t, ptr, len, cursor_start, cursor_end, out_taken)`: the composition in progress, drawn underlined by the focused text control at its caret and never in any text getter. `cursor_start`/`cursor_end` are a byte range into the text (`PRISM_PREEDIT_NO_CURSOR` in `cursor_start`: none; start > end is `PRISM_ERR_ARG`; each end clamps to `u16`). `len == 0` clears; invalid UTF-8 also clears. `*out_taken` is 1 iff a focused control drew it. A NULL `ptr` with `len > 0` is `PRISM_ERR_NULL`; a tree with no pixel session is `PRISM_ERR_STATE`.
- `prism_tree_text_anchor(t, &x, &y, &w, &h, &active)`: the focused text control's caret rect in surface pixels (after the preedit), `active` 0 and zeros when none. Every out-pointer is optional.
- `prism_tree_take_composition_cancel(t)`: 1 once after prism committed the composition itself on an internal focus move (the preedit's text was inserted into its old owner), then 0. The host tells its IME to discard what it still holds (`ImmNotifyIME(CPS_CANCEL)`).

Call order: `prism_tree_text_anchor` after each frame, moving the IME window; `prism_tree_preedit` on every composition change; an empty preedit when the composition ends or is cancelled (a text key through `prism_tree_key` ends it too, as `PixelSession.text` does, and a scalar that repeats the start of what an internal focus move already committed into the old field is swallowed and answers consumed, so a host may commit scalar by scalar); `prism_tree_take_composition_cancel` after each frame. A host that does nothing keeps today's behaviour (the platform's own composition window). C#: `SetPreedit(text, cursor)` (cursor a UTF-16 index), `TryGetTextAnchor`, `TakeCompositionCancel`.

### 9k. Style, Themed, mnemonics and copy (ABI 5.3, A1, 01M9V871N)

All additive; the four `prism_{textblock,border,textinput,radiobutton}_set_fg` exports stay and write the same field as the generic one.

**Style override.** `prism_control_set_fg(c, color)`, `prism_control_set_bg(c, color)` and `prism_control_set_elevation(c, e)` write `Control.style` on every kind. `color` is a `prism_color` (0 is unset, 9 to 14 the host roles); `e` is a `prism_elevation` (0 unset, so the control type's own default; 1 flat, 2 raised, 3 recessed). A byte outside its enum is `PRISM_ERR_ARG` and writes nothing. A style applies to the control and the parts it builds, never to content it holds (a GroupBox's child keeps the theme). Part targets: `prism_tableview_set_column_style(c, col, fg, bg)` (a column's data cells, over the table's style, under the row style; `col` past the last column is `PRISM_ERR_ARG`), `prism_tableview_set_header_style(c, fg, bg)`, `prism_tabcontrol_set_selected_tab_style(c, fg, bg)` (the selected tab's ink and fill), and `prism_control_on_row_style(c, fn)` for a List, TableView or TreeView with `typedef void (*prism_row_style_fn)(PrismControl*, uint32_t row, PrismStyle* out, void* user)`. `row` is the List's index, the TableView's data row (right under a sort) or the TreeView's visible row; `*out` arrives zeroed and a byte that is not a valid colour or elevation reads as unset. The hook runs while the control draws: keep it quick and do not touch the tree. A NULL `fn` clears it; any other kind is `PRISM_ERR_KIND`. A colour never carries meaning alone, so a host that ignores a style loses decoration, not information. C#: `Control.Foreground`, `Background`, `Elevation` (and `Mnemonics`), `Style`, `RowControl.RowStyle` on List, TableView and TreeView, `TableView.SetColumnStyle` / `SetHeaderStyle`, `TabControl.SetSelectedTabStyle`.

**Themed.** `prism_themed_new(t, child, theme)` scopes a `prism_theme` preset's eight colours over one child; `prism_themed_new_colors(t, child, colors, n)` takes them directly, `n` exactly `PRISM_PIXEL_COLORS` (8) `prism_color` bytes in `prism_color_token` order (bg, fg, accent, danger, hover, border, bevel_light, bevel_dark). Everything under the scope reads the palette over the outer theme (density and pixel metrics are inherited; a control's own style still wins). A garbage tag or colour is NULL with `PRISM_ERR_ARG`, a short or long `n` too, a NULL `colors` is `PRISM_ERR_NULL`; a refused constructor leaves the child free to adopt. C#: `new Themed(tree, child, PrismTheme.Light)` or `new Themed(tree, child, new Palette(...))`.

**Mnemonics.** `prism_control_set_mnemonics(c, on)` sets `Control.mnemonics`, valid on every kind. On, the label is `&`-marked text: the marker is stripped, the character after it is underlined, Alt plus that character activates the control through `prism_tree_key` (and every other host), and `&&` is one literal `&`. The labelled kinds start on, so a label passed to `prism_button_new`, `_checkbox_new`, `_radiobutton_new`, `_groupbox_new`, `_expander_new`, `_accordion_new` or `_tabcontrol_new` (and the button inside a ToolBar) is `&`-marked: **behaviour change** for a caller whose label already contains `&` (a bare `&` followed by a letter now hides the `&` and binds Alt+letter; write `&&`, or call `prism_control_set_mnemonics(c, 0)` for a label that is user data). A TextBlock is plain text until set on, which makes it a caption for the next control in the ring. Off, the label shows as typed and the chord is not claimed.

**Copy.** A List, TableView or TreeView copies its selection on Ctrl+C / Ctrl+Insert (the cursor row's cells TAB-joined for a table, the label for a tree, the item for a list). `prism_control_set_copy(c, mode)`: 0 the built-in text, 1 off (the key goes on unconsumed); anything else `PRISM_ERR_ARG`, any other kind `PRISM_ERR_KIND`. `prism_control_on_copy(c, fn)` replaces the text: `fn` is `void (*)(PrismControl*, PrismCopyOut* out, void* user)` and calls `prism_copy_put(out, ptr, len)` (UTF-8, copied at the call, any number of times) while it runs; outside a copy callback `prism_copy_put` is `PRISM_ERR_STATE`, and a failed put fails the copy. A NULL `fn` (or `_set_copy(c, 0)`) restores the built-in text. A copy that wrote nothing writes nothing to the clipboard and does not call `on_copied`; the chord is still consumed. `prism_control_on_copied(c, fn)` is told, after a copy that offered text, what the clipboard answered: `fn(PrismControl*, uint8_t result, void* user)` with 0 ok, 1 sent (OSC 52 or the browser: unconfirmable), 2 unsupported, 3 failed; NULL clears it. `prism_tree_key` needs no change: the chord reaches the control through the focus ring. C#: `RowControl.Copy` (`CopyMode`), `CopyText` (`Func<string?>`), the `Copied` event (`ClipboardResult`).

### 9l. System colours (ABI 5.3, Y2, 01M9V871S)

Additive, riding 5.3 (unreleased; no bump): a host that does nothing keeps the built-in classic light set, and no existing theme tag moves.

- `PRISM_THEME_SYSTEM` (`prism_theme` 5, C# `PrismTheme.System`): the system theme (`theme.system_native`) for `prism_tree_layout_px` and `PrismPixelOptions.theme`: no fixed colours, the host's own, in the native metrics. `prism_themed_new(t, child, PRISM_THEME_SYSTEM)` scopes a subtree back to the system look. It is a tag appended to the list, not a `presetByName` entry (the system theme is not in that list). With `PRISM_PIXEL_OPT_COLORS` the caller's colours pin the palette as for any base.
- `prism_tree_set_system_colors(t, colors, flags)` (C# `PrismTree.SetSystemColors(SystemColors)`): `colors` points at 8 `uint32_t`, `0x00RRGGBB`, in the order bg, fg, accent, danger, hover, border, bevel_light, bevel_dark (as `PrismPixelOptions.colors`); `flags` `PRISM_SYSTEM_COLORS_DARK` (1) and `PRISM_SYSTEM_COLORS_HIGH_CONTRAST` (2). They are what `PRISM_THEME_SYSTEM` and every `PRISM_COLOR_SYS_*` colour resolve to on the pixel seam. Valid before the first `prism_tree_layout_px` (the session it creates takes them) and at any time after, including from a callback: the surface repaints on the next frame with no layout pass, so the host calls it again whenever the OS theme, high contrast or light and dark changes. A tree on a fixed theme with no `sys_*` colour repaints the same pixels. NULL `colors` is `PRISM_ERR_NULL`; an unknown flag bit is `PRISM_ERR_ARG` and changes nothing.

## Rejected

- **Expose raw `*Control` as the handle.** Cheaper by one tag compare; makes every wrong-typed call
  silent UB. Rejected on the foreign-caller premise (§2).
- **NUL-terminated strings.** Conventional C, wrong for UTF-8 with embedded NUL and wrong for a
  library whose native text type carries a length (§3).
- **Per-action `user` pointers.** More flexible, and unused: the wrapper object is the natural single
  owner and dispatches per verb itself (§4).
- **Route `run` through `runApp`'s `buildTree` callback with a global.** Hidden state to satisfy a
  signature; refactor the signature instead (§1).
- **A wire protocol instead of a DLL** (C# as a remote VM sending a tree description to a Zig host).
  A different product — cross-process, latency-bearing, tied to a display server — and prism's
  existing wire (`SemanticWire`, `RemotePane`) is a *consumer* of projections, not an authoring
  protocol. Not a shortcut to this work; possibly a later one.
- **Per-control free.** A freed-but-referenced control is the classic binding crash; the retained
  model does not need it (§2).
- **`bool` and `i32` signal kinds.** Proposed in the first draft; the census found no binder for either.
  Kept out until a control binds one.
- **Header emitted by `-femit-h`.** Emits only the C half; the C# half would drift (§12).
- **A children pointer per menu descriptor** (`{…, const PrismMenuItemDesc* children, size_t n}`). Mirrors
  `Item.sub_items` exactly and reads naturally in C; but C# must pin every sub-array separately, a pointer
  graph admits cycles and shared sub-arrays the library must detect, and it is a second encoding of the
  problem §3a already solves (§3a).
- **A second, tree-shaped ContextMenu constructor beside the flat one.** Additive, so a minor bump and no
  broken caller. There is no out-of-tree caller to protect, and it leaves two constructors for one control
  forever in a generated header — the compatibility shim the house stance declines (§9b).
- **Linking separately built menus** (`prism_contextmenu_set_submenu(menu, row, child)`). Additive too, and
  every submenu is an ordinary caller-created handle. But the menu tree becomes mutable after construction
  — link-after-open, double-link, and cycles each need a guard; each child needs its own `on_invoke` and
  its own index space; and the win32 projection still needs a whole `sub_items` tree stitched from the
  links (§9b).
- **A fresh child Node per `open_submenu`.** The simplest ownership story, and an unbounded arena leak
  across open/close cycles (§9b).
- **Caller-filled out-arrays for a string list** (`(ptrs[], lens[], cap, out_n)`, 01M28J4W2's option a).
  Pointers into caller memory break "a foreign caller's arrays are movable" — C# cannot keep a string
  pinned past the callback's return; the variant writing into tree-owned byte and length arrays keeps
  eval's simplicity but caps both count and bytes, and a callback cannot be retried for a bigger buffer
  without re-running the caller's code (§4a).
- **A pull iterator** (`count_fn(prefix)` then `get_fn(i, out, cap)`). No re-entrancy; but the caller must
  hold its list across N+1 callbacks with nothing to key it by, the list can change between `count` and
  `get`, and each `get` is a capped out-buffer again (§4a).
- **A delimiter-joined list in eval's out-buffer.** Zero new ABI. An in-band delimiter is exactly what §3's
  `(ptr, len)` exists to avoid — no byte of a UTF-8 string is reserved — and the whole list shares one cap.
- **A per-control push export** (`prism_repl_add_candidate(repl, …)` during the callback). The same
  mechanics as the sink, but the callback's write authority is the whole Repl, and every later list
  callback needs its own export plus its own "collecting" state; the sink is that, defined once (§4a).
- **Two exports, `prism_tree_text` and a typed `prism_tree_key(key, mods)`** (§9j). Doubles the three per-control
  key exports as well, and the browser ABI needs the integer form regardless.
- **An additive minor with new key exports beside the old.** Leaves the sentinel path alive in the library and
  two key encodings in the header; the house stance on shims (the second ContextMenu constructor, below).
- **A caller-supplied CompletionPopup** (`prism_repl_set_popup(repl, popup)` + `set_popup_layer`). Mirrors
  the Zig caller-owned field and needs no accessor; but the Repl rewrites the popup's `candidates`, `ctx`
  and `on_accept`, so the popup's own C registration silently dies, and parenting it into the layout,
  sharing it between two Repls, or pushing it independently each need a guard. A Repl-owned popup makes
  those states unrepresentable (§9b).

## Invariants

- The core (`src/core`, `src/controls`, …) never imports `cabi`; `cabi` compiles only for hosted targets.
- No `*Control`, `[]const u8`, Zig error, or Zig panic crosses the boundary.
- Every typed export checks `kind`; every enum off the boundary is check-converted.
- The header and the C# bindings are generated from one table (`src/cabi/spec.zig` via
  `tools/gen-cabi.zig`, §12); `zig build cabi-check` enforces that the committed artifacts never drift
  from a fresh generation.
- A managed exception is parked and rethrown on the managed side; it never unwinds native frames.
- A published package pairs a `Prism.dll` and natives of ONE ABI major (§11a): the header, the binding's
  `AbiMajor`, and each native binary's own `PRISM_ABI_STAMP` must agree or the pack fails — and the
  package's version IS that ABI.
- A signal belongs to exactly one tree, like a control (BUG-1, 01M1TAHM6C): every `bind`/ctor-time-signal
  export checks the signal's tree against the control's and is `PRISM_ERR_ARG` on a mismatch — a
  cross-tree bind is checked and rejected, never silent UB (the managed C# side checks it too, as an
  `ArgumentException`, before the native call).
- `prism_control_add_action(slider | numericupdown, PRISM_VERB_SET_VALUE, cap, NULL)` sets the cap that gates the control's built-in `set_value` (keys, native input, `prism_control_invoke`); a non-NULL callback or any other built-in verb stays `PRISM_ERR_ARG` (b9 K1).
- `prism_control_set_invoke_caps` is `PRISM_ERR_KIND` on any control kind without a settable,
  control-level `invoke_caps` field (Button/Checkbox/RadioButton/Tag/ContextMenu/Slider/NumericUpDown carry one; Tag added
  01M1TAHM6C, BUG-3; ContextMenu's keyboard 01M28T85G; the keyboard's `set_value` for Slider/NumericUpDown, 01M970B8X); TableView carries `invoke_caps` too, but PER CELL,
  so it stays `PRISM_ERR_KIND` there and each cell declares its own in `PrismCellButtonDesc` (§4b). An
  out-of-range item index is `PRISM_ERR_ARG` uniformly across every export that takes one (N3,
  01M1TAHM6C) — never a silent clamp or no-op, even where the underlying native-Zig control itself
  clamps for a same-process caller. That includes `prism_treeview_set_cursor`, `prism_tableview_set_row_cursor`
  and `_click_header`, `prism_pagination_set_page`, `prism_stepper_set_current` (index at or past the count) and
  `prism_timepicker_set_hour`/`_set_minute` (past 23/59) and their constructors (01M970B8B): each answers
  `PRISM_ERR_ARG` and leaves the control as it was.
- A constructor whose Zig `init` can refuse its arguments (the generator derives it from the `init`'s error-union
  return type, no spec flag) answers NULL with `prism_tree_last_error` = `PRISM_ERR_ARG` and constructs nothing
  (`cabi.statusOf` maps `InvalidRange`/`InvalidDate`): `prism_slider_new` and `prism_numericupdown_new` with `min > max`
  or a NaN/infinite `min`, `max` or `step` (a NaN `value` is not an error: it clamps to `min`);
  `prism_calendar_new` with a month outside 1..12 or a year outside 1..9999; `prism_datepicker_new` with those or a
  day past the days-in-month (day 0, "no selection", stays valid; the dates are proleptic
  Gregorian); `prism_grid_new` with more than `PRISM_MAX_GRID_TRACKS` columns or rows (`Grid.init`'s `TooManyTracks`; `PlacementMismatch` for a `placement` not parallel to `children`), the one such constructor with children: they are recovered without being marked, `init` runs, and only then are they parented, so a refusal leaves them free to adopt (01M970B8F). `_set_value` and a bound signal clamp at read, so a signal written NaN or `1e20` from outside never
  reaches a cast or a painter (01M970B8D).
- `prism_control_set_state` takes `DISABLED|CHECKED|SELECTED`; any other bit is `PRISM_ERR_ARG`. `HOVERED` is a known
  bit but is not settable: the pointer router owns it, so the call ignores that bit and keeps the control's current
  hover.
- `PrismPixelOptions.bevel_depth` is a mode (0 or 1); a larger value is `PRISM_ERR_ARG`.
- A recursive descriptor is a §3a array, accepted or rejected whole by the one depth rule; a row's
  pre-order index is its identity in every per-item callback.
- A `PrismStrSink` is writable only inside the callback that received it; an uncommitted or failed sink is
  discarded whole; a consumer never rewrites sink storage a control still borrows.
- Every handle the library creates on a caller's behalf (a cascade child, the Repl's popup) is tree-owned,
  born `parented`, stable for the tree's life, keeps every field a caller set on it across every re-open,
  and is returned through an export before `prism_tree_overlay_top`/`_hit_test` can surface it.
- Every overlay entry's open-state is its membership in `tree.overlay` — the cascade's and the Repl
  popup's alike — never a flag cached beside the layer; each consumer of the layer reads its changes
  through its own generation, never a bit another consumer can clear.
- One key rule in every projection: the topmost overlay entry that takes keys takes every key; else the
  FocusRing.
- `prism_tree_semantic`'s stream names its own layout (byte 1); a reader rejects a layout it doesn't know.
