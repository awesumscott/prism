# prism

A capability-shaped UI tree in Zig — **one retained declarative tree, three projections per node**: a
*render* projection (cells for a terminal / framebuffer-text, or pixels for a GUI compositor) and a
capability-gated *semantic* projection (role / state / `{verb, cap}` actions). The same tree drives a
GUI, shell TUI programs, accessibility, and agent control — without scraping. A WPF/MVVM × SpectreConsole
mash-up, but the semantic face is first-class and the actions are capabilities.

Design + rationale: Enix's `semantic-ui.md` + `docs/` (the projection + Views notes;
`c-abi.md` — the C ABI + C# bindings, contract in `include/prism_c.h`; `pointer-model.md`,
`desktop-host.md` — the desktop window host, built, awaiting its hands-on list; `accessibility-web.md` — built, awaiting a screen-reader pass); backlog
in `TODO.md`. A standalone library; Enix consumes it as a `build.zig.zon` dependency, the GUI +
automation-tree foundation of its display server. Its gate is `scripts/gate.sh` (host tests, the
x86_64-windows-gnu cross-build with the win32-verify test binary and the Windows tools, the wasm32 library check, the browser host build and its Node harness, the headless examples run,
the C# xunit suite when `dotnet` is found, the
desktop host (the wgz adapters and shell, the Windows cross-build with it, and on Linux the shell run under Xvfb) against the pinned wgz, prism fetched by URL and built as Enix and trk-gui consume it (Enix's freestanding entry compiled), the doc
cites, `zig fmt`).

## Source layout

`src/prism.zig` is a thin **barrel** that re-exports the flat public API. The library is organized by
subsystem, one directory each, so it grows control-by-control. Dependencies point inward — every
subsystem imports `core/`, never the barrel back — and each directory has a sub-barrel (`<dir>.zig`);
tests live beside the code they cover.

```
core/         geometry · cell (Color/Cell) · surface · control (protocol + semantic face) · buf · glyphs (tier policy)
reactivity/   signal — explicit-deps Signal(T)
text/         unicode — grapheme segmentation + display width (regen via tools/gen-unicode.py) · cp437 (VGA-text encoding)
render/       draw (paint) · compositor (ANSI diff) · vga_text (CP437 text-mode) · framebuffer (cell→pixels)
controls/     leaves — text_block · button · checkbox · list · text_input · progress_bar · radio_button ·
                combo_box · slider · numeric_up_down · separator · image (alt-text box; an app-owned pixel buffer in pixel hosts) · scroll_bar; composites —
                group_box · tab_control · scroll_viewer · expander · tool_bar · tree_view · table_view ·
                status_bar; value APIs — message_box · menu  (a neutral concept + per-backend mapping each)
  panels/       stack_panel · grid · canvas · dock_panel · wrap_panel · uniform_grid   …layout containers
  decorators/   border                                                                 …single-child wrappers
input/        focus — FocusRing + routed input
scheduling/   scheduler — the dirty-flag frame scheduler
semantic/     projection (semanticView · invokeAction) · text_sink (SemanticText)
backends/     terminal — the `prism_terminal` runtime (Terminal dispatcher + the frame loop `run`):
                term_posix (Linux/macOS/BSD) · term_windows (Win32 console) · enix (seam → render.vga_text)
              win32 — the `prism_win32` native-widget backend (USER32): window/title bar + `present`
                maps leaf controls → STATIC/BUTTON child HWNDs (layout controls just position them)
              web — the `prism_web` module, the wasm32 browser host: `web_core.zig` (the export bodies over a
                `PixelSession`, host-tested) behind `web.zig`'s scalar `export fn`s; `runApp`'s wasm arm
                registers the session, the page drives it (`web_demo` example, `zig build web`);
                `web/prism_web.js` is the page half (DOM-free core + `mount`; `mount`'s `a11y` option, on by
                default, is the accessibility mirror: a keyed ARIA overlay over the canvas, fed by
                `semantic/mirror_sink.zig`'s `SemanticMirror` through `prism_web_mirror`/`_act`/`_a11y`),
                `examples/web/index.html` the example page, `tools/web-harness.mjs` the Node harness
                (`zig build web-test`)
              desktop — `desktop_core.zig`, the desktop window host's core: `DesktopApp` over a `PixelSession`
                behind a `Shell` (present, text input), host-tested with no dependency; `desktop_wgz.zig` and
                `desktop_shell_wgz.zig` are the wgz adapters and shell, built only under `-Ddesktop=wgz`
                (`desktop-host.md`)
cabi/         the C ABI (`prism_c` module → libprism_c.so / prism_c.dll, the `cabi` build step): every
                function in `include/prism_c.h` — 56 controls in `spec.zig`'s table (TextBlock/Button/
                Checkbox/StackPanel/Border frozen from slice 1, 31 more class-A generated, 7 class-C
                descriptor-array controls — ComboBox/CompletionPopup/StatusBar/PropertyGrid/RichText/
                TabControl/Grid — via the `items_str`/`items_struct`/`items_track` ArgKinds, + 13 more
                hand-adapted controls — TextInput/TextArea/Console/Repl class B, RadioButton/RemotePane/
                ScrollViewer class D (01M1ST0DP/E4), Accordion/TreeView/List/TableView/Breadcrumb/
                ContextMenu the last class-C controls (01M1SZMYSK) — plus Tag's second `initClosable`
                ctor variant), the four signal kinds, the headless cell layout/frame/row_text/key/semantic
                seam, its PIXEL twin — the host-embed seam a WinForms/WPF/Avalonia host renders prism
                content into its OWN window through (`layout_px`/`frame_px`/`pixels`/`pointer`, c-abi.md
                §9c) — and
                `prism_tree_run` over `run_app.zig`'s `runRoot`. `cabi_test.zig` (hand-ported + per-fix +
                class-C + hand-adapter host-unit tests) and `generated_test.zig`
                (mechanical per-control tests) are pulled into `cabi.zig`'s `test {}` block.
                `generated.zig` + the header + the C# `NativeMethods.Generated.cs`/wrapper classes +
                `generated_test.zig` are produced from `spec.zig` by `tools/gen-cabi.zig` (`zig build
                cabi-gen` to regenerate, `cabi-check` — wired into `zig build test` — to catch drift).
                Design: `c-abi.md` §12. A peer of `backends/`, imported by nothing else.

examples/     standalone programs (each its own exe + `zig build run-<name>`):
                projections (headless tour — the default `zig build run`) · dashboard (interactive, needs a TTY)
                live_gallery (interactive gallery, TTY) · runapp_demo (one tree, `--mode ...`) · web_demo (the browser host's program)
                a11y_reader (AT-style consumer) · cell_gallery / fb_gallery (headless; cell and framebuffer projections)
                win32_window · win32_gallery · win32_popup_demo (native USER32 widgets from a prism tree — Windows targets only)
```

Builds for Linux, macOS, and Windows from one tree — the library is platform-free, so only the
`backends/` terminal struct differs per OS (comptime-selected by `@import("builtin").os.tag`). Zig
cross-compiles, e.g. `zig build -Dtarget=x86_64-windows-gnu`. The library module alone also builds
for `wasm32-freestanding` (`zig build check-wasm32`). `zig build -Dtarget=wasm32-wasi` builds the headless examples only: `prism_terminal` `@compileError`s on wasm (no TTY; drive the Scheduler from the `prism` module, as `examples/cell_gallery.zig` does), so the terminal/`prism_app` examples and `prism_c` (needs libc) are skipped there. The browser host is its own build: `zig build web` (also part of the default install) builds `web_demo` for wasm32-freestanding and wasm32-wasi (reactor) into `zig-out/web/`, and `zig build check-web` adds the `prism_web` compile-fail probes; `runApp` on wasm defaults to `.window` and registers the session with the page. Enix presents via the display server
(future) or the VGA text-mode core (`render/vga_text.zig`, host-tested).

*Desktop window.* `.window` on a hosted OS is a real pixel window when the build asks for it: `zig build -Ddesktop=wgz`
(Windows, and Linux on X11; fetches wgz, pinned by URL in `build.zig.zon`, which a consumer without the option never does except `input_only` for a Windows target, while prism's own root build fetches the input-only package for its host tests; Zig 0.17.1's `--fork` cannot load wgz (its `wgz_input` path dependency), so an unpushed wgz is tested by pointing `build.zig.zon` at it temporarily (`.path`) or by pushing and bumping the pin; `-Dgpu-impl` is wgz's own option and takes wgz's default (the port, wgz's Zig webgpu.h, Vulkan-only, on Windows and Linux) unless `-Dgpu-impl=wgpu_native` is named, for machines with no Vulkan driver; on Linux the window needs `DISPLAY`, `libxcb.so.1` and a Vulkan driver, and no `DISPLAY` is `error.NoWindowSystem`, `PRISM_ERR_UNSUPPORTED` in the C ABI). `runApp` and `prism_tree_run` then open the window for `Mode.window` when `Options.window_sink` is null (the
default), on the thread that called them, with every callback on that thread. A named sink (`.summary`, `.ppm`, `.pixel`) is
still render-to-buffer, and a build without the option prints the summary as before (`prism_tree_run` answers
`PRISM_ERR_UNSUPPORTED`). Try it: `zig build run-web_demo -Ddesktop=wgz -- --mode window` (`runapp_demo` takes `--ppm` for the PPM sink, which opens no window); `sh scripts/desktop-drive.sh` drives it
on the Windows desktop from WSL, and `zig build desktop-verify-x11 -Ddesktop=wgz` drives the Linux shell headless under Xvfb (lavapipe, XTEST, `GetImage`). Clipboard is `.unsupported` in this host. An app that uses wgz itself depends on it at prism's pin and passes wgz's `depArgs` to that dependency, so it shares prism's wgz instance (otherwise `file exists in modules 'wgz' and 'wgz0'`). See `desktop-host.md`.

The `-Dlive` demo is **confirmed running on Linux, macOS, and Windows** (2026-06-19; Windows in both
`cmd` and PowerShell) — focus/arrows/activation and terminal-resize reflow all working.

## Status

**Slice 1 — the layout keystone (done).** `Surface` (a cell buffer), the `Control`
Measure/Arrange/render vtable protocol, `StackPanel`, `TextBlock`, render-to-cells.

**Slice 2 — the dynamic loop (done).** `Signal(T)` with **explicit bind-time deps** (the ruled model)
+ the three-level invalidation (`measure`/`arrange`/`visual`, cascading); `TextBlock.bindText` reads
through its signal and a changing `set` invalidates only the bound node. The **ANSI-diff compositor**
(`diffToAnsi`) emits the minimal delta between two `Surface`s — only changed cells, skipping unchanged
ones inside a changed region. 9 host tests; `zig build run` shows a `signal.set → invalidate → diff`.

**Slice 3 — the semantic projection (done).** Every `Control` carries a semantic face — `role`, `state`,
and `{verb, cap}` `actions` — and `semanticView(cap_set)` walks the tree emitting only what a holder may
observe + act on: **redaction-default** (unheld ⇒ omitted, with its subtree), **opt-in tombstones**
(unheld-but-sealed ⇒ an acknowledged existence), and **per-action attenuation** (a visible node whose
verbs are individually gated). Native vocabulary, DERIVEd from ARIA, not an interop interface. 11 host
tests; `zig build run` projects one tree through an agent's cap-set and the user's.

**Slice 4 — the interactive loop (done; runs in a real TTY).** `term.zig`: raw mode + alt-screen +
window-size query + the live render loop (lay out → render → diff → present the minimal delta → swap),
re-sizing each frame; every keypress updates a bound `Signal`, so you watch reactivity + the minimal
diff over a real terminal; `q`/Esc/Ctrl-C quits. Kept *out* of `prism.zig` so the library stays
platform-free + host-tested; compiled only under `-Dlive` (the default build/tests don't touch it).

## Slice 5 — correctness floor + the invocation half (done)

**5a — grapheme-cluster + display-width text.** `src/unicode.zig` is the **seam**: a `GraphemeIterator`
+ `charWidth`/`displayWidth` over isolated, regeneration-friendly range tables. A `Cell` now holds a
whole **grapheme cluster** (not one `u21`), so combining marks + wide CJK + emoji (ZWJ sequences, flags)
render correctly; a width-2 glyph owns its cell plus a continuation cell. Measure counts columns, not
bytes. The Unicode data is generated from the UCD (15.1, `src/text/unicode_data.zig`) behind the seam;
`tools/gen-unicode.py <UCD-dir>` regenerates the tables to track a Unicode release without touching the
cell grid (full UAX-#29 / a drop-in Unicode lib are the same swap).

**5b — `Grid` + `Border` + focus/routed input.** `Grid` with per-axis `.fixed`/`.auto`/`.star` tracks
(star = weighted share of the leftover) and (row, col) placement; `Border`, a one-cell box-drawing frame
decorator; a `FocusRing` (explicit tab order) that owns the `focused` state and routes keys (Tab cycles,
the rest go to the focused control's `on_keystroke`). `Button` (an interactive leaf) ties these together: it's
focusable, highlights while focused, and on Enter/Space invokes its own cap-checked action.

**5c — dirty-flag frame scheduler.** `Scheduler.frame()` runs only the dirty passes and skips a fully
idle frame entirely (no relayout, no paint, no present); the `-Dlive` loop and a resize drive it.

**5d — invocable cap-checked actions.** `invokeAction(node, verb, caps)` drives the UI by verb: the cap
that the semantic projection uses to *hide* an action is re-checked on invoke, so a guessed hidden verb
is still `Denied`; a disabled node refuses every verb (`Disabled`) and an action with no handler says so (`NoHandler`). Handlers write `Signal`s, so a verb produces a reactive update.

## Slice 6+ — the control surface, theming, and Enix adoption (done)

**A broad control set** (`controls/`): the leaves, composites, layout panels, and value APIs listed in the
source map above — the VB6/WPF/Avalonia/GTK/Cocoa parity set. Each is a *neutral prism concept* with a cell
render + semantic face, and (where it's a native widget) a `WidgetKind` the win32 backend maps to a real
USER32/commctrl control. `src/gallery/gallery.zig`'s `GalleryScene` (49 controls, static/non-VM by
design) composes the breadth of them in one tree — hosted natively by `examples/win32_gallery.zig` (which also appends five
"W32 …" real-Windows check pages from `examples/win32_checks_view.zig`, with an on-screen event log, via `GalleryScene.addPage`;
`prism-win32_gallery_nomanifest` is the same program without the manifest) and
by Enix's `user/win/prismdemo.zig`. `examples/gallery_view.zig`'s `GalleryVM`/`GalleryView` is the MVVM
sibling (a smaller, reactive control set), hosted by `examples/cell_gallery.zig`/`fb_gallery.zig`
(headless) and embedded, with a TextInput row, by `examples/live_gallery.zig` (`run-live_gallery`, interactive terminal, on `terminal.runOpts`).

**Theming** (`core/theme.zig`): a `Theme` is a function from semantic role → tokens
(`{bg,fg,accent,danger,hover,border,bevel_light,bevel_dark}` + `Density`), carried per-window on
`Surface.theme` — **not** folded into `LayoutContext` (per-projection measurement *mechanism* vs per-user
appearance *policy*: a different authority + lifetime; a pixel backend BUILDS its LayoutContext font metrics
*from* the theme — composition, not merge). Presets: `default` (black/green hacker), `light`,
`high_contrast`, `classic`. Controls resolve colors through `s.theme`; bevel tokens drive raised/recessed
elevation. (Enix's `theming.md`.)

**Win32 native projection** (`backends/win32.zig`): the fourth projection — the same `Control` tree drives
real USER32 widgets (an HWND per leaf) with GDI text measurement, reactive `sync()`, native menus
(HMENU + accelerators), MessageBox, a status bar, and change-event wiring (tab swap, slider/combo events).
Windows-only; cross-compiles `-Dtarget=x86_64-windows-gnu`.

*Manifest.* A native host needs the comctl32-v6 + Per-Monitor-V2 manifest embedded in its **EXE** (Windows reads it
only from the process's own executable): v6 gives themed controls and a floating combo list. A Zig consumer gets it in
one call from its `build.zig`: `@import("prism").addWin32Manifest(prism_dep, exe)`, where `prism_dep =
b.dependency("prism", .{ ... })`. prism's own exes use the same helper. Without v6 everything still works: a combo's
HWND is always sized to its selection field plus its dropped list (`src/backends/win32_combo.zig`), so the dropdown
shows on any comctl32 version while layout keeps treating the combo as its cell height.

**Enix adoption — DM4 M0 (done):** prism compiles into an Enix ring-3 ELF and renders a `Control` tree to a
cell `Surface` (`user/win/prismdemo.zig`, QEMU-TAP asserted). **Next:** M1 (present the Surface to the screen via
`render/vga_text.zig` / `render/framebuffer.zig` + keyboard input), M2 (the cap-gated `semanticView` over the
display-server window protocol — the design's red-team trigger, Enix's `semantic-ui.md`). Standalone
tails: full UAX-#29 behind the unicode seam, per-subtree incremental measure, a pixel `Surface` backend.

## Run

```
zig build test           # host unit tests (the library; slices 1-5)
zig build run            # headless: ONE dashboard tree (Border▸StackPanel▸Grid of Buttons + bound
                         #   value + Unicode clusters) shown as cell render, minimal diff, idle-skip,
                         #   column widths, the two semantic projections, and drive-by-verb
zig build run -Dlive     # interactive: the same dashboard in your terminal — Tab moves focus,
                         #   Enter/Space invokes the focused button, the bound counter updates (q quits)
python3 tools/gen-unicode.py <UCD-dir>   # regenerate src/text/unicode_data.zig (width + GCB/InCB/ExtPic tables) for a new release
zig build web            # the browser host's wasm (freestanding + wasi reactor) into zig-out/web/
zig build web-test       # Node harness (tools/web-harness.mjs) asserting on both built wasm tags
                         #   in the browser: serve the repo root (python3 -m http.server) and open /examples/web/
sh scripts/web-shot.sh   # after `zig build web`: headless Chromium screenshot check of that page (not a gate leg)
sh scripts/win32-drive.sh   # from WSL: build the win32 gallery exes + tools/win32_drive.zig, drive them on the Windows desktop, save a PNG per page (not a gate leg)
zig build desktop-verify-x11 -Ddesktop=wgz   # Linux: the wgz shell under an Xvfb of its own (lavapipe, XTEST in, GetImage out; needs Xvfb and a Vulkan driver; the gate's desktop leg runs it when both exist)
sh scripts/desktop-drive.sh   # from WSL: build web_demo with -Ddesktop=wgz, run `--mode window` on the Windows desktop with posted messages and PrintWindow captures, close it with WM_CLOSE (not a gate leg)
sh scripts/conpty-check.sh   # from WSL: run the C# sample's --mode terminal on a real Windows pseudo console (tools/conpty_run.zig), assert the VT stream and input (not a gate leg)
node scripts/web-check.cjs   # after `zig build web`: Playwright input and display checks on Chromium, Firefox, WebKit (not a gate leg;
                         #   playwright-core from ../wgz's tools/browser-smoke, see the script's header)
```
Prefix builds with `ZIG_LOCAL_CACHE_DIR=$(sh ../../scripts/cache-dir.sh)` — the repo's cache
convention: one global cache shared by every tree, one local cache *per tree*, derived rather than
typed (`01M0NF7JC`, `01M1WZ2SY`). Not `/tmp`: it is a 16 G tmpfs that concurrent build caches ENOSPC
into a phantom SIGBUS.
Needs Zig 0.17.1 (`minimum_zig_version`; the build uses the 0.17 configurer/maker split, so earlier toolchains do not configure).

## License

GPL-3.0-only; the text is in `LICENSE`.
