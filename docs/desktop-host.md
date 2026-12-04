# prism desktop window host — a pixel window over a wgz shell

`[candidate]` — promotes to `[built]` when `web_demo` has run in a desktop window on Windows (done, below) and the hands-on list under "What each tier can prove" is recorded seen or not seen by a person (not done). Everything else is built: the core (`backends/desktop_core.zig`, 01M8XMCPK, host-tested), the build wiring (`-Ddesktop=wgz`, the lazy `deps/wgz` shim naming `../wgz`, `prism_desktop`), the wgz adapters (`backends/desktop_wgz.zig`, 01M8XMCPM), the shell (`backends/desktop_shell_wgz.zig`, 01M8XMCPMV, proved on Windows by `zig build desktop-verify -Ddesktop=wgz`) and the entry (01M8XMCPN: `Options.window_sink`, the `.window` arm of `runApp` and of `prism_tree_run`, `web_demo --mode window`; `PRISM_ABI_MINOR` 10, `c-abi.md` 9i).
A Projection 2 pixel host over `PixelSession` (`rendering-projections.md` "Pixel hosts"), not native widgets
(Projection 3, §3 there). The shell was ruled 2026-12-01 (01M8QSBZJ): wgz, the ecosystem's GPU and
platform-window layer, and no per-OS window code in prism. Windows first; Linux and macOS follow wgz's windows.

**Problem.** A prism program that shows a framebuffer (the FPGA emulator front end) has a browser host and
no desktop one. On a hosted OS `Mode.window` rasterizes once and prints a summary or a PPM
(`run_app.zig` `runWindow`); the Win32 arm is `.native`, OS widgets. A terminal cannot show a pixel.

**Forces.**
- What the host must supply is small and already specified: a window, a present of `0x00RRGGBB` words by
  damage rect, a frame opportunity with a monotonic time, physical keys as the W3C `code` set, committed
  text with the platform's IME placed at `textAnchor`, the pointer stream of `pointer-model.md`, and the
  display scale. Everything else is `PixelSession`.
- wgz supplies most of it on Windows today (read 2026-12-03, its Zig pin is prism's, 0.17.1):
  `win32.HostWindow` (a top-level window and its message pump) holding a `win32.ChildWindow` (the surface's
  HWND), whose window procedure pushes `input.InputEvent`s (`pointer`, `metrics`, `key`, `text`, `focus`) into a
  thread-safe queue; `ChildWindow.setTextInput(enabled, rect)` attaches the IME and places its candidate window;
  `frame_loop.FrameLoop` acquires, calls back and presents, idle-gated by `Options.on_tick`; `surface.Surface`
  over D3D12 or Vulkan. It meets the same input contract on a WebGPU canvas, has an Android surface, and has no
  Linux or macOS window yet.
- wgz splits threads: the window's thread pumps messages, a render thread it spawns runs the loop, and the
  queue joins them, so a drag-resize or a menu's modal loop does not stop frames. A window belongs to the thread
  that created it.
- prism's contract is one thread: every callback fires on the thread that entered `run` (`c-abi.md` §8), and
  the C# wrapper throws on any other.
- A `PixelSurface` word is the bytes B, G, R, 0 in memory, which is `bgra8_unorm` with a zero alpha. Measured
  on this box (Intel Arc, D3D12): the surface's preferred format is `bgra8_unorm`; words written into a
  `bgra8_unorm` texture by rect and copied into the surface texture come out of `PrintWindow` as the same
  colors, with no validation error and no shader.
- wgz's `Key` uses the same DOM `code` names as prism's, in a different order and with more keys; each
  enum's ordinals are frozen by its own web shim. Its `KeyEvent` names the physical key and, since wgz 2007b42, the
  character it types (`char`); `text` arrives only while text input is on, which also attaches the IME.
- wgz's default WebGPU implementation is a pinned wgpu-native static library (libc, and a 13.6 MB Debug
  exe for the probe above). Its Zig port (`-Dgpu-impl=port`) is Vulkan-only and mid-build.
- prism has no dependency and no C. The library and `prism_web` link nothing; only `prism_c` needs libc.
  Enix and trk-gui fetch prism by URL, where a sibling checkout does not exist, and Enix roots its own module at
  `run_app.zig` with `prism` as its only import. A lazy path dependency whose directory is missing is not an error
  until it is asked for, but one whose path leaves the package fails every URL fetch of the package, lazy or not
  (measured, 0.17.1: "dependency path outside project").

**Chosen shape: a platform-free, stepped `DesktopApp` that owns the session and every decision, behind a
narrow `Shell`; the shell is wgz's window, input queue and frame loop, with the session on the thread that
called `runApp`.**

1. **The split is the browser host's.** `backends/desktop_core.zig` is to the shell what `web_core.zig` is to
   `web.zig`: plain host-tested functions over a `PixelSession`, built and tested in every configuration.
   `DesktopApp` takes `ShellEvent`s (resize with scale, key with repeat, mods and the character it types, text
   commit, pointer, wheel, focus, close request) through `event`, and is stepped by
   `frame(now) -> idle | painted | quit`, as `WebApp` is; it calls back through `Shell`
   (`present(pixels, w, h, rect)`, `setTextInput(?caret_rect)`). The shell holds no policy and no prism state.
   The module is `prism_desktop`.

2. **Entry: `Mode.window`, the mode the browser already uses for the same thing.** `Options.window_sink`
   becomes optional. Null opens the interactive window when a shell is built in and is `.summary` as today
   when none is; a named sink is always render-to-buffer, so tests and the PPM dump are unchanged. The Win32
   arm does not share it: `.native` stays OS widgets. The build option is `-Ddesktop=wgz` (default none):
   `backends/desktop_wgz.zig` is compiled, and `prism_app` imports it, only then, behind the comptime gate
   `prism_win32` already has. wgz is reached through `deps/wgz`, a shim package outside `.paths` whose only
   job is the path dependency on the sibling `../wgz`; prism depends on the shim lazily and asks for it only
   under the option, so no existing module gains a dependency, a build without the sibling checkout is
   unchanged, and a fetched prism has no path that leaves it. `run_app.zig` reads the option on a hosted OS
   only, so a module rooted there with `prism` alone (Enix's) still compiles. `prism_tree_run`
   reaches the window through the same mode when `libprism_c` is built with the option.

3. **Threads: the caller's thread is the session's.** `runApp` runs wgz's frame loop on the thread that called
   it (`FrameLoop.run`), so `on_tick`, every handler and every C ABI callback keep `c-abi.md` §8. The shell starts one more
   thread, the window thread, which creates the `HostWindow` and `ChildWindow`, pumps their messages (`HostWindow.wait`,
   woken by `wake`) and does nothing else. wgz's queue carries its events to the session; `setTextInput` is callable
   from any thread. The window thread is told to leave only after the session has released the surface, so the
   surface never outlives its window; the allocator `run` is given is used from both threads.

4. **The frame is the stepped form of the shared one.** wgz's tick drains the queue into `event`, then calls
   `frame(now)` with wgz's monotonic clock as the `Instant`. `painted`, or a frame wgz says is owed (a
   reconfigured or lost surface), answers `render`; `quit` stops the loop; otherwise the answer is `poll` at
   the display's refresh interval (`Metrics.refresh_ns`, set as `Tick.poll_ns`) when the program has an `on_tick`
   (60 Hz when unknown) and `idle` when it has none, which sleeps until the queue wakes it. A painting program is paced by the vsync of its presents.
   A minimized window has no size. wgz still runs the tick for it (its `width` is 0, `forced` false, nothing is
   acquired or presented, whatever the answer), paced by the `poll` answer or woken by input and a resize. The shell
   tells the core the window cannot be seen (`visible` false) and a size back (`visible` true, a whole present owed
   and a full repaint), so a minimized window paints nothing, uploads nothing and presents nothing, while the app's
   `on_tick` (and so a C caller's per-tick hook and its timers) and the close request are still honoured: closing a
   minimized window from the taskbar ends `run` without a restore. The answer is `poll` when the program has an
   `on_tick`, `idle` otherwise.

5. **Present by damage, composed on the GPU.** The shell keeps one texture the size of the surface, in the
   surface's format (`bgra8_unorm` or its sRGB twin, the bytes the session's words are). A painted frame uploads `damage()` into it from the session's buffer in place (the buffer's row
   pitch, no copy), and every presented frame, painted or owed, copies the whole texture into the acquired
   surface texture (`Options.usage` with `copy_dst`). A swapchain's buffers are not each other's history, so
   the copy is whole while the upload is the damage; an owed frame needs no repaint because the texture is
   always complete. No pipeline and no shader. A surface whose preferred format is `rgba8_unorm` (or its sRGB
   twin) takes a texture in that format and the shell's own swizzled copy of the damage rows (`toRgba`, into a
   scratch buffer); any other format is `error.UnsupportedSurfaceFormat`.

6. **Keys.** A wgz `KeyEvent` maps to a prism `Key` by name at comptime (item 10) and enters as an edge
   through `keyEdge`. An unconsumed `down` or `repeat` is translated by the core into the existing `u21`
   vocabulary: command keys from a table (Enter, Tab and back-tab, Escape, Backspace, the arrows and the
   editing sentinels, the Menu key and Shift+F10 as `KeySentinel.context`, Ctrl with a letter as its C0
   code), anything else from the character the shell reported for that press. While a text control is focused
   the core turns the shell's text input on with the caret rect, converted from surface pixels, and does not
   translate printable keys, so text enters once, as committed scalars through `PixelSession.text` (hoisted
   from `WebApp.text`). Composition stays in the platform's own window. An Escape nothing claims does nothing:
   a window is closed by its close request, which sets the quit flag. `Options.quit_keys` is the terminal's.

7. **Scale.** The session works in device pixels. wgz's `Metrics` carries the client size in physical pixels
   and the scale; `PixelSession.resizeScaled(w, h, scale_milli)` holds the rule `WebApp.resize` has now (box
   model by `scaledFor`, the bitmap face at the rounded integer scale) for both hosts. The first size is
   `Options.width` by `height` cells at the face's cell size, times the window's scale once it exists. The
   process is Per-Monitor-V2 by the manifest prism's exes embed (`addWin32Manifest`).

8. **Pointer.** wgz's positions are already surface pixels. The primary pointer becomes `PointerInput`
   (`pointer-model.md` item 8) through `PixelSession.pointerReported`; further touch contacts are not
   forwarded, as in the browser. wgz reports the first button down and the last up as `down` and `up` and any
   other button change as a `move` naming the button, which the shell turns back into that button's edge. A
   wheel travel is in notches (a precision touchpad's fractions too) and scales by the system's setting from wgz's
   `Metrics`: `dy = -wheel_y * lines_per_notch * 120` in lines, a page a notch when the setting is a page, nothing
   when the user turned wheel scrolling off; horizontally `chars_per_notch`. Pointer events carry no modifiers, so
   the shell keeps the ones the last key event reported. wgz holds platform capture from a press to the last
   release itself, so the shell has no capture call. Focus loss is `hostFocus(false)`, which cancels the
   pointer and releases held keys; wgz has already sent the key-ups.

9. **One window.** One `runApp` is one window and one session. A second window is a second session, which
   nothing here prevents and nothing here designs.

10. **Two vocabularies, one adapter.** prism's `Key`, `Mods` and pointer types stay prism's; wgz's stay wgz's.
    `desktop_wgz.zig` maps wgz's `Key` to prism's by tag name at comptime, with a comptime check and a test that every prism key
    has a source (the one exception, `intl_ro`, which wgz has no key for, is named), so neither table can drift from the other unnoticed and no third list exists. `Key` gains
    `context_menu` (appended). The library cannot import wgz (the purity rule, wasm, Enix), and both ordinal
    orders are other ABIs' contracts, so a shared enum would have to be a third package every prism build
    depends on. What the ruling removes is the third copy of the platform decoders: the desktop host has none.
    prism's own Win32 scancode decoder and web shim stay, serving the native-widget backend and a canvas host
    that needs no WebGPU.

11. **The GPU implementation is wgz's choice, passed through.** The dependency is built with wgz's default,
    wgpu-native: the only implementation with D3D12 and the one wgz's Windows tests run. prism forwards
    `-Dgpu-impl` unchanged. The present of item 5 uses only a texture write and a texture copy, so it needs no
    shader path from the port when the port has a Windows surface.

12. **The clipboard stays `.unsupported`** in this host, as `rendering-projections.md` "Host services" lists
    it. wgz rules host-shell services out of its scope, and prism's Win32 clipboard code belongs to the native
    backend's pump.

**What wgz lacked, and has.** Five items were filed for wgz's tracker (arc "prism support") and landed there
(wgz 2007b42); the shell uses each. A caller-thread blocking `FrameLoop.run` (one atomic run state, `requestStop`
from a tick, `Tick.poll_ns` for the pacing); `KeyEvent.char`, the layout-mapped character of a press (the DOM's
`key`, 0 for a key that types none), which the adapter hands the core so a command key is right on another layout;
the close request, a flag on `HostWindow` and `InputEvent.close_request` in order with the input, with destruction
left to the host so the loop stops before the surface dies; a blocking `HostWindow.wait` with `wake`; and
`Metrics.refresh_ns`, `lines_per_notch` and `chars_per_notch` (`QueryDisplayConfig`, the wheel settings), which pace
the loop and scale the wheel. What is still missing, each unlocking its platform here with no prism change beyond
the build's target check: *a Linux window and input path* (filed there, 01M8R44HM; its X11 window exists and has no
refresh or wheel setting yet, so 60 Hz and three lines) and *a macOS window with a CAMetalLayer surface* (not filed).

**Rejected.**
- **SDL3, or prism's own X11, Wayland and AppKit shells.** The first draft's recommendation and its
  alternative; ruled out by 01M8QSBZJ. Platform windows are built once, in wgz, for every consumer.
- **The session on wgz's render thread, `runApp`'s thread pumping messages.** wgz's own demo shape and no wgz
  change. Every callback would then fire on a thread other than the one that entered `run`: `c-abi.md` §8
  breaks and the C# wrapper throws.
- **The session and the pump on one thread, without wgz's loop** (acquire and present from `runApp`'s loop).
  One thread and no queue; but a drag-resize or a system menu stops frames and time for as long as it lasts,
  which an emulator shows, and prism would re-derive wgz's reconfigure and owed-frame handling.
- **One shared key vocabulary.** Item 10.
- **Write the whole buffer into each acquired surface texture.** No second texture; but the upload is whole
  every frame (8 MB at 1920x1080) where the damage is usually one control.
- **A textured triangle through a render pipeline.** It scales and converts for free; nothing here scales, the
  bytes already match, and it adds a WGSL shader and wgz's shader build step to a present that needs neither.
- **Text input always on, so `text` is the translated stream.** It would give layout-mapped characters with no
  wgz change, and attach the IME while a Button or a table has focus, where a CJK user's `j` would compose.
- **A new `Mode`.** `.window` already means "the pixel session, presented" on wasm. A second name would
  make a program choose its mode by target.
- **Quit on Escape**, the terminal arms' rule. A window has a close request, and an emulator uses Escape.
- **Drive the window from the C ABI's pixel seam with a C# shell.** That is the embedding mode
  (`c-abi.md` §9c), where the host owns the window; a Zig program calling `runApp` owns none.

**Invariants.**
- The shell holds no prism state and makes no routing decision.
- No module gains a dependency unless the build names the shell.
- Every callback fires on the thread that entered `run`.
- The frame is tick, quit check, gate, raster, present, in that order; a present happens only for a painted
  frame or one the surface is owed, and an owed one repaints nothing.
- Text enters once: as committed scalars while a text control is focused, as translated keys otherwise.
- prism's `Key` and wgz's name the same keys by the same names; the mapping is derived, never listed (`intl_ro`, which wgz lacks, is the one named exception).

**What each tier can prove.**
- *Host tests, core against a recording fake `Shell`* (every platform, no dependency). A first frame presents
  the whole surface and an idle one presents nothing; an Image-only frame presents its damage rect; an owed
  frame presents the whole surface with no repaint, and a hidden window runs the app's tick and nothing else (no paint, no present). A key reaches `on_key_edge`. With a TextInput focused a text commit
  inserts once and the same key's `down` is not translated; with a Button focused it is, from the reported
  character, and from the US legend when none is reported. `setTextInput` gets the caret rect while a text
  control is focused and null otherwise. A resize at scale 2000 doubles the cell size. A close request makes
  the next frame `quit`. With no `on_tick` an idle frame answers idle, with one it answers poll. Focus loss
  after a `down` delivers one `up`. A button change reported as a move becomes that button's edge. Sabotages:
  present unconditionally; translate while text is focused; skip the release.
- *The adapter, at comptime and in a host test.* Every prism `Key` has a wgz key of the same name (except the named `intl_ro`,
  which wgz does not have, so nothing maps to it); a wgz key prism lacks maps to nothing. One test per adapter
  function (key, mods, key event, the first-contact filter, a button change as a move, the wheel, metrics),
  run by `zig build test -Ddesktop=wgz` and by a gate leg that skips when `../wgz` does not exist.
- *The shell, on Windows from WSL* (`zig build desktop-verify -Ddesktop=wgz`: a cross-built test exe,
  `backends/desktop_verify.zig`, run through interop, as `build-win32-verify` and wgz's `test-windows` are; the
  option is what makes the build resolve wgz, so the step fails with a message without it; not a gate leg, it needs
  a desktop session). Key, character and mouse messages posted to the child HWND reach the session (posted, not
  `SendInput`: a process started through interop does not get the foreground; a posted key goes through the
  window thread's `TranslateMessage`, which makes the one `WM_CHAR` a real key makes); the window captured with
  `PrintWindow` (`PW_RENDERFULLCONTENT`, the host window, cropped to the child's client area) equals `pixels()` word
  for word; after one control changes, the last texture write is the session's damage rect and under half the surface
  (the shell counts its writes and keeps the last rect) and the capture still equals `pixels()`; a `WM_CLOSE` ends
  `run`; a title that is not UTF-8 is `run`'s error, not a crash; every callback ran on the calling thread. The driver
  runs from the session's own tick, so it needs no second thread. Sabotages: upload nothing after the first frame
  (the capture differs in the changed control's pixels, and the upload count is wrong); run the session on the window
  thread (callbacks are counted on a foreign thread).
- *The default build.* With `-Ddesktop` unset the module graph is unchanged, `.window` prints the summary, and
  the build succeeds with no wgz checkout beside it (host tests in `run_app.zig`: a named sink never opens a window,
  a null one is the summary, or `error.NoWindowSystem` where the option is set on a target wgz has no window for;
  and `cabi_test.zig`: `prism_tree_run` refuses `PRISM_MODE_WINDOW` without the host). `scripts/package-check.sh` (a gate leg) fetches the working
  tree by URL into a throwaway consumer and builds both consumer shapes: the dependency's own `prism` and
  `prism_app` modules, and `run_app.zig` rooted in the consumer's own freestanding module.
- *`web_demo --mode window` on Windows, from WSL* (`scripts/desktop-drive.sh`: `prism-web_demo.exe`, built with
  `-Ddesktop=wgz` for x86_64-windows-gnu, driven by `win32-drive --web-demo`; posted messages only, `PrintWindow`
  captures, not a gate leg). **Run 2026-12-03 on Windows, Intel Arc (D3D12), 225% display scale: 14 passed, 0 failed.**
  The window opened at 1080x432 client pixels (60x24 cells at the bitmap face's integer scale 2, in a 2.25-scaled
  window); its capture held 64+ distinct colours and showed the TextInput, "Click me", "Pause", the status line, the
  plasma picture, the Slider and the first ScrollViewer row (the 60x24 cell grid is smaller than the demo's content, so
  the table is below the fold); the picture changed between captures 400 ms apart (19200 pixels); a posted click on
  the TextInput and two posted `WM_CHAR`s ("hi") changed its row (368 pixels); a posted click on Pause made two captures
  500 ms apart identical (0 pixels), where without the click they differed by 19200; a posted `WM_CLOSE` to the host
  window ended the process with exit code 0. Sabotages, each reverted: no Pause click (the identical-captures check
  failed, 19200 pixels differ), no `WM_CHAR`s (the typed-row check failed, 0 pixels), no `WM_CLOSE` (still running after
  10 s). Not covered by it: key edges and the IME (desktop-verify's), scroll, a second monitor, the hands-on list.
- *Hands-on, each recorded seen or not seen.* **None recorded yet; a person does these (01M8QSBEB).** A CJK IME: the candidate window sits at the caret, only the
  commit inserts, and whether the preedit string is visible anywhere. A second monitor at another scale. Held
  keys across alt-tab return to none. A Slider dragged outside the window keeps following. A touchpad scroll
  is smooth and a wheel notch is the system's lines per notch. A drag-resize keeps animating. On Linux and macOS, when wgz has
  those windows: the same list, and the window has decorations under GNOME on Wayland.
