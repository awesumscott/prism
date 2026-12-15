# prism desktop window host — a pixel window over a wgz shell

`[candidate]` — promotes to `[built]` when `web_demo` has run in a desktop window on Windows (done, below) and on Linux X11 (done under Xvfb, below) and the hands-on list under "What each tier can prove" is recorded seen or not seen by a person (not done). Everything else is built: the core (`backends/desktop_core.zig`, 01M8XMCPK, host-tested), the build wiring (`-Ddesktop=wgz`, the lazy URL dependency on wgz, `prism_desktop`), the wgz adapters (`backends/desktop_wgz.zig`, 01M8XMCPM), the shell (`backends/desktop_shell_wgz.zig`, 01M8XMCPMV, proved on Windows by `zig build desktop-verify -Ddesktop=wgz` and on Linux X11 by `zig build desktop-verify-x11 -Ddesktop=wgz`, 01M8ZKGWN) and the entry (01M8XMCPN: `Options.window_sink`, the `.window` arm of `runApp` and of `prism_tree_run`, `web_demo --mode window`; `PRISM_ABI_MINOR` 10, `c-abi.md` 9i).
A Projection 2 pixel host over `PixelSession` (`rendering-projections.md` "Pixel hosts"), not native widgets
(Projection 3, §3 there). The shell was ruled 2026-12-01 (01M8QSBZJ): wgz, the ecosystem's GPU and
platform-window layer, and no per-OS window code in prism. Windows first, then Linux on X11 (item 13); macOS and Wayland follow wgz's windows.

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
  over D3D12 or Vulkan. It meets the same input contract on a WebGPU canvas, has an Android surface, has X11 windows on Linux
  (`wgz.linux`, the same `HostWindow` and `ChildWindow` names, no libxcb or Xlib for the window itself), and has no
  macOS window yet.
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
- wgz offers two WebGPU implementations: a pinned wgpu-native static library (libc; `web_demo` for Windows at
  `-Doptimize=ReleaseSmall` is 11.2 MB) and its Zig port (complete Vulkan backend: textures, copies, surfaces; 0.92 MB for
  the same exe; MB is 10^6 bytes throughout this page). prism builds the port by default; D3D12 and Metal backends for the port are coming in wgz.
- prism's library has no dependency and no C. The library and `prism_web` link nothing; only `prism_c` needs libc.
  Enix and trk-gui fetch prism by URL, where a sibling checkout does not exist, and Enix roots its own module at
  `run_app.zig` with `prism` as its only import; its freestanding build resolves no wgz. The one dependency is the
  lazy URL one on wgz (item 2). A path dependency that leaves the package fails every URL fetch of the package, lazy
  or not (measured, 0.17.1: "dependency path outside project"), which is why wgz is a URL and not `../wgz`.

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
   `prism_win32` already has. wgz is a lazy URL dependency pinned in `build.zig.zon` (commit and hash); prism asks for it only
   under the option, and, as `input_only` (wgz publishes `wgz_input` alone and fetches no GPU package), for a
   Windows target, where the win32 backend imports `wgz_input`. Prism's own root build also fetches that input-only
   package on every host, for its host tests (`win32_keys`, `win32_sash`, `wgz_key_map`); a consumer (prism as a
   dependency) on a non-Windows target without the option fetches none (`scripts/package-check.sh` leg 3b), so no
   existing module gains a dependency and a fetched prism has no path that leaves it. Each compilation takes `wgz`
   and `wgz_input` from one wgz instance (two would put wgz's input.zig in two modules); under `-Ddesktop=wgz` the
   root build's host tests take an input-only instance next to the full one, and no compilation mixes them. A consumer that uses wgz itself (its own windows, input, GPU) declares a `wgz` dependency at prism's pin and passes
   wgz's `depArgs` (`b.dependency("wgz", wgz_build.depArgs(b, target, optimize))`, `wgz_build = @import("wgz")`): the target,
   the mode and every wgz option, which is the arguments prism passes too (prism declares no `-Dgpu-impl` of its own; wgz's
   `options` declares it and the rest on prism's builder, and the defaults are wgz's), so both resolve one instance. Hand-built
   arguments are a second instance and fail with `file exists in modules 'wgz' and 'wgz0'` (`scripts/package-check.sh` leg 5).
   A wgz option the consumer sets on its own command line reaches prism only if the consumer forwards it to its prism dependency.
   Zig 0.17.1's `--fork` cannot load wgz (its `wgz_input` path dependency), so an unpushed wgz is tested by pointing `build.zig.zon` at it temporarily (`.path`) or by pushing and bumping the pin; the gate's desktop legs always test the pin. A wgz option on a
   cold cache (`-Ddesktop=wgz -Dgpu-impl=wgpu_native` before wgz is fetched) is accepted because `build.zig` declares
   placeholders for wgz's option names until the fetch, and fails the build if they differ from wgz's `Options`
   (`scripts/package-check.sh` leg 6). `run_app.zig` reads the option on a hosted OS
   only, so a module rooted there with `prism` alone (Enix's) still compiles. `prism_tree_run`
   reaches the window through the same mode when `libprism_c` is built with the option.

3. **Threads: the caller's thread is the session's.** `runApp` runs wgz's frame loop on the thread that called
   it (`FrameLoop.run`), so `on_tick`, every handler and every C ABI callback keep `c-abi.md` §8. The shell starts one more
   thread, the window thread, which creates the `HostWindow` and `ChildWindow` and the GPU instance and surface (on X11 the
   surface's server connection is the child's, drained by its `pump`, so wgz makes `createSurface` a window-thread call), pumps
   their messages (`HostWindow.wait`, woken by `wake`) and does nothing else. wgz's queue carries its events to the session; `setTextInput` is callable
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
   twin) takes a texture in that format and the shell's own swizzled copy of the damage rows (`pixel_surface.toRgbaWords`, into a
   scratch buffer); any other format is `error.UnsupportedSurfaceFormat`.

6. **Keys.** A wgz `KeyEvent` maps to a prism `Key` by name at comptime (item 10) and enters as an edge
   through `keyEdge`. An unconsumed `down` or `repeat` becomes a `Keystroke`: a key without a legend is a chord with its
   modifiers (Enter, Tab, Escape, Backspace, the arrows, Home/End, PgUp/PgDn, Insert, Delete, F1..F12, the Menu
   key), Ctrl with a letter is that chord (the letter the layout types when it is an ASCII one, whatever the physical key: Dvorak Ctrl+S is the `;` key, AZERTY Ctrl+A the key that types A; a printable non-letter character such as Dvorak's `'` names no letter chord; the physical key when the shell reported no usable character or a non-Latin one; the page's `translateKey` reads `KeyboardEvent.code` the same way, so Ctrl+C on a Cyrillic layout copies in both; Meta with a letter is the one deliberate difference, the page reading Cmd as the Mac's Ctrl and the host declining the Windows or Super key, pinned in `key_cases.json` as `host_declines`), Alt (with or without Shift, no Ctrl or Meta) with an ASCII letter or a digit-row digit is the access-key chord (an Alt+numpad digit is neither chord nor text: Windows Alt-codes), keyed the same way (AZERTY's A is `a`; the physical letter or digit key when no character was reported or, off macOS, when the character is not ASCII, so a Cyrillic or Greek layout reaches the Latin mnemonic; macOS Option's composed character is text: `translate` knows macOS from its build target, `translateFor(apple, ...)` takes it explicitly), in a text field too; it reaches `routeLoopKey`'s mnemonic step, and an unclaimed one is ignored. wgz swallows `WM_SYSCHAR`, so a consumed chord does not reach `DefWindowProc`'s beep (read from wgz's `surface_win32_tests`, not heard on a real desktop). Anything else is text from the character the shell reported for that press. While a text control is focused
   the core turns the shell's text input on with the caret rect, converted from surface pixels, and does not
   translate printable keys, so text enters once, as committed scalars through `PixelSession.text` (hoisted
   from `WebApp.text`). `translate` and the web page's `translateKey` share one case table, `src/backends/key_cases.json`
   (a host test runs it through `translate`, the web harness through `translateKey`), so the two cannot drift apart. The shell asks wgz for preedit (`ChildOptions.preedit`) and forwards each composition as `ShellEvent.preedit`; the focused text control draws it at the caret (rendering-projections.md) and the candidate window is placed at the preedit cursor. A focus move during a composition is committed into the old field by the session, which the shell answers with `ChildWindow.cancelComposition()` (`PixelSession.takeCompositionCancel`), and the core turns text input off and on again at the new caret so the platform ends what it holds. An Escape nothing claims does nothing:
   a window is closed by its close request, which sets the quit flag. `Options.quit_keys` is the terminal's.

7. **Scale.** The session works in device pixels. wgz's `Metrics` carries the client size in physical pixels
   and the scale; `PixelSession.resizeScaled(w, h, scale_milli)` holds the rule `WebApp.resize` has now (box
   model by `scaledFor`, the bitmap face at the rounded integer scale) for both hosts. The first size is
   `Options.width` by `height` cells at the face's cell size, times the window's scale once it exists. The
   process is Per-Monitor-V2 by the manifest prism's exes embed (`addWin32Manifest`). On X11 the scale is `Xft.dpi` / 96 from the
   root window's `RESOURCE_MANAGER` (1 when it sets none, as a bare Xvfb does), followed as that property changes.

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
    the `wgz_key_map` module (`backends/wgz_key_map.zig`, created once per configuration in `build.zig` over that configuration's `prism` and `wgz_input`, and imported by name by `desktop_wgz.zig` and `win32_keys.zig`) maps wgz's `Key` to prism's by tag name at comptime, with a comptime check and a test that every prism key
    has a source (a prism key wgz lacked would have to be named; none is), so neither table can drift from the other unnoticed and no third list exists. `Key` gains
    `context_menu` (appended). The library cannot import wgz (the purity rule, wasm, Enix), and both ordinal
    orders are other ABIs' contracts, so a shared enum would have to be a third package every prism build
    depends on. What the ruling removes is the third copy of the platform decoders: the desktop host has none.
    The Win32 native backend decodes scancodes through wgz's `wgz_input` too (`win32_keys.zig` keeps only the wgz-to-prism
    key map by tag name; its scancode table is deleted, 01M978DQN). prism's web shim stays, serving a canvas host
    that needs no WebGPU.

11. **The port by default.** `-Dgpu-impl` is wgz's option (declared on prism's builder by wgz's `options`) and defaults, in wgz, to `port` on
    Windows and Linux, its Zig implementation of webgpu.h; prism passes it on with wgz's `depArgs`. The present of item 5 is a
    `writeTexture` of the damage rect and a `copyTextureToTexture` into the surface texture, with no pipeline and no
    shader, so the port's textures, copies and surfaces are all it needs. The port is Vulkan-only today: a machine
    with no Vulkan driver (Windows on ARM, many VMs or remote sessions) gets `error.GraphicsUnavailable`, and builds
    with `-Dgpu-impl=wgpu_native` (D3D12, Vulkan, GL). The gate's desktop leg runs host tests, the Windows
    cross-build and desktop-verify-x11 on the port, and tests and cross-builds the wgpu_native opt-in so it cannot
    rot (`desktop_wgz.zig` asserts the unset option resolves to `port`). Sizes, `web_demo` for x86_64-windows-gnu at
    `-Doptimize=ReleaseSmall`: port 961,536 bytes, wgpu_native 11,217,408 bytes.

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
the loop and scale the wheel. Linux X11 followed (wgz X1 to X5, 99bf246: window, Vulkan surface, XInput 2.2 pointer, keys, focus and keymap text; item 13).
Linux has since gained the IME (wgz X6), the display's refresh rate (a RANDR client, `Metrics.refresh_ns`) and 0 x 0 metrics for an unmapped window (item 13).
What is still missing: *Linux's own wheel settings* (wgz.linux reports the default three lines and three characters a notch), *Wayland* (W1 to W4) and *a macOS window with a CAMetalLayer surface* (not filed), each unlocking its
platform or setting here with no prism change beyond the build's target check.

13. **Linux on X11: the same shell, a different `plat`.** `desktop_shell_wgz.zig` picks `wgz.win32` or `wgz.linux` at
    comptime (`supported` is Windows or Linux that is not Android; `has_desktop_window`, `runApp` and the C ABI follow from the
    build option as before, and `run_app.zig`'s `NoWindowSystem` is what any other target answers). The loop, the tick, the present
    and the handoff are shared; the differences are the window's creation (`HostWindow.create(alloc, utf8_title, w, h, true, .auto)`,
    `ChildWindow.create(alloc, .{ .host = host }, ...)`), the ids `Options.on_open` sees (`Window.host_window` and `child_window`
    are `HWND`s or X window ids; a test that drives wgz's IME gets the `ChildWindow` from `Options.on_window`, on the window thread), and a damage hook (an X server with no compositor throws a covered window's contents away and
    sends `Expose`; the hook is `FrameLoop.invalidate`, and the texture is whole, so one more frame restores it).
    - *No display.* `DISPLAY` unset, empty or malformed, a server that cannot be reached, or one that refuses the connection
      (`NoDisplay`, `ConnectFailed`, `AuthFailed` in wgz) is `error.NoWindowSystem`, so `PRISM_ERR_UNSUPPORTED` through
      `prism_tree_run` (`c-abi.md` 9i), as for a target with no window at all. A title that is not UTF-8 is `error.InvalidUtf8`,
      as on Windows. An X server without XInput 2.2 or XKEYBOARD is `error.GraphicsUnavailable` (logged), the same error as a
      missing surface.
    - *No GPU path.* wgz opens a second connection for Vulkan with `libxcb.so.1` (`dlopen`ed); without it `createSurface` is
      `CreateFailed` and the window works on. The shell does not run on a window it cannot present to: that, no Vulkan
      loader or driver, and an adapter with no surface format are `error.GraphicsUnavailable`, with one warning in the log naming
      what is needed. No crash and no hang (the window thread leaves through the handoff as for any failed session).
    - *Errors.* `desktop_shell_wgz.run` returns `Error || error{ InvalidUtf8, OutOfMemory }`, never a wgz error: every wgz
      failure is mapped at the boundary, on both platforms (no instance, adapter, device or surface is `GraphicsUnavailable`,
      logged once; a window thread that could not start is `WindowFailed`; a loop or device error, `FrameFailed`). `run_app.RunError`
      is the superset the C ABI switches over exhaustively (`cabi.runStatusOf`).
    - *Text.* `KeyEvent.char` and `text` come from the server's keymap and the locale's Compose file (wgz X5, 99bf246), so
      dead keys and Compose sequences commit once as `text` while a text control is focused; `ChildWindow.setTextInput`
      takes the caret rect and ignores it. The IME is wgz X6 (ibus and fcitx5 over D-Bus), and the shell asks for `preedit` on Linux as on Windows (item 6), so the
      composition is drawn in the field and the daemon draws only the candidates. Not tested against a real daemon, only
      wgz's fake (below; `desktop-verify-x11` drives the whole tree once with the fake speaking fcitx5's interface and once with ibus's), so a person with ibus or fcitx5 still has to look.
    - *Refresh and wheel.* `Metrics.refresh_ns` is the refresh interval of the RANDR CRTC under the window's centre, read again when the window moves or
      resizes and on RANDR's change events, and the shell paces the loop with it. It is 0 (so the 16.67 ms default) when the
      server has no RANDR 1.3 or the window is off every output. The wheel settings are 3 lines and 3 characters a notch, as on the web.
    - *Minimized.* wgz.linux treats an unmapped window, or one whose host is unmapped (an iconified window), as hidden and reports 0 x 0
      metrics until it is mapped again, as a minimised Win32 window does, so item 4's zero-size path runs on X11 too: a minimized
      window stops painting, uploading and presenting.
    - *Windows of its own.* Nothing here assumes a window manager: under Xvfb there is none, the keyboard focus is set by hand
      (the verify does), and the window sits at the root's origin.
    - *Wayland* is wgz W1 to W4; `Backend.wayland` is `NoDisplay` there until then, so a Wayland-only session without XWayland
      is `NoWindowSystem`.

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
  every frame (8.3 MB at 1920x1080, 4 bytes a pixel) where the damage is usually one control.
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
- prism's `Key` and wgz's name the same keys by the same names; the mapping is derived, never listed (no exceptions since wgz gained `intl_ro`).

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
- *The adapter, at comptime and in a host test.* Every prism `Key` has a wgz key of the same name
  (a key wgz lacked would have to be named; none is); a wgz key prism lacks maps to nothing. One test per adapter
  function (key, mods, key event, the first-contact filter, a button change as a move, the wheel, metrics),
  run by `zig build test -Ddesktop=wgz` and by a gate leg (against the pinned wgz).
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
- *The shell, on Linux, headless* (`zig build desktop-verify-x11 -Ddesktop=wgz`: the same `backends/desktop_verify.zig` built native, one
  driver and two platforms chosen at comptime; the gate's desktop leg runs it when Xvfb and a Vulkan driver exist and prints a SKIP
  line naming the missing one otherwise). The test starts an Xvfb of its own (display number chosen from 90 up with neither `/tmp/.X<n>-lock` nor `/tmp/.X11-unix/X<n>`, never `-displayfd`: WSLg's `X0` has a socket and no lock, so the server would take 0 on its abstract socket and the desktop's clients would land in it; abstract socket only, a 1024x768x24 screen),
  points `DISPLAY` at it and the Vulkan loader at lavapipe (the first `lvp_icd*.json` in `/usr/share/vulkan/icd.d` or `/etc/vulkan/icd.d`: Debian's `lvp_icd.json`, Fedora's and Arch's `lvp_icd.x86_64.json`; unless the caller set `VK_ICD_FILENAMES` or
  `VK_DRIVER_FILES`), so it needs no GPU, no desktop and no WSLg. Input is XTEST from a second X connection, which the server turns into
  real key and XInput 2 pointer events (wgz's own tests inject the same way; wgz exports no rig, so the verify reaches its wire
  client through the type of `ChildWindow.conn`); `SetInputFocus` by hand (no window manager); the close is a `WM_DELETE_WINDOW`
  client message to the host window. The capture is `GetImage` on the child window, compared word for word with `pixels()`. The same
  steps as Windows: first upload whole and capture equal; an arrow key reaches `on_key_edge`; three typed keys enter the `TextInput`
  once as "abc"; the last upload is the damage rect and under half the surface and the capture still equals; a Space invokes the
  Button as a translated key; a click invokes it as a pointer; the close request ends `run`; every callback on the calling thread.
  Also: no `DISPLAY` (empty) and a display with no server (`:9999`) are `NoWindowSystem`, a title that is not UTF-8 is
  `InvalidUtf8`, and a Vulkan loader pointed at no driver is `GraphicsUnavailable`. Sabotages: upload nothing after the first
  frame (the capture differs in 934 of 86400 pixels), and the session on the window thread (82 of 82 callbacks foreign). The
  C ABI's no-`DISPLAY` answer (`PRISM_ERR_UNSUPPORTED`) is `cabi_test.zig`'s, run under `-Ddesktop=wgz` with `DISPLAY` emptied. Not
  covered: a missing `libxcb.so.1` (the `CreateFailed` mapping is the same code as the no-driver case, but nothing removes the
  library), a real IME (desktop-verify drives wgz's fakes: `wgz.linux.testing.ime` on Linux, `wgz.win32.testing.FakeIme` on Windows: a composition reaches the focused TextInput as its preedit with its text untouched and the capture equal to `pixels()`, a commit replaces it, a focus move to another field commits the composition into the first and the IME is told to discard it), a window manager, a second monitor, the hands-on list.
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
  window ended the process with exit code 0 (wgpu_native, the default then). Sabotages, each reverted: no Pause click (the identical-captures check
  failed, 19200 pixels differ), no `WM_CHAR`s (the typed-row check failed, 0 pixels), no `WM_CLOSE` (still running after
  10 s). Not covered by it: key edges and the IME (desktop-verify's), scroll, a second monitor, the hands-on list.
  **Run 2026-12-06 on the same machine, on the port (`-Dgpu-impl=port`, now the default): `win32-drive: 17 passed, 0 failed, 0 skipped`** (the color, animation, typed-row, Pause and close checks above all PASS). `zig build desktop-verify -Ddesktop=wgz` on the port FAILS at step `stress` on this machine (steps settle..click ok; "0 stale against a whole repaint, 41 captures differed from pixels() (0 persistent)", worst 1387 px at (528,214), the same on two runs); the same command with `-Dgpu-impl=wgpu_native` PASSes ("100 changes: 0 stale, 0 captures differed"). Open as a wgz item: the port's Windows present can be captured stale by `PrintWindow` for a frame.
- *`web_demo --mode window` on Linux X11, under Xvfb.* **Run 2026-12-04 (WSL2, Xvfb 1024x768x24 with no window manager, lavapipe, wgz's then-default wgpu_native; no `-Dgpu-impl`).** `prism-web_demo --mode window`, built with `-Ddesktop=wgz`, opened a 480x192 window (60x24 cells at scale 1) named "prism" at the root's origin; a root capture (`xwd`) showed 14723 distinct colours in it, and a second capture a second later differed in 14720 pixels (the plasma picture runs); a `WM_DELETE_WINDOW` client message to it ended the process with exit code 0. By hand, not a script: there is no Linux counterpart of `desktop-drive.sh`'s clicks, typed characters and captures, which `desktop-verify-x11` covers on its own tree. No sabotage was run for this by-hand check.
- *Hands-on, each recorded seen or not seen.* **Recorded 2026-12-04/05 by a person, `web_demo --mode window`:** Windows 11 at 225%, Intel Arc: seen, held keys across alt-tab return to none; a Slider dragged outside the window keeps following; a wheel notch is 3 rows; a drag-resize keeps animating. Not seen: a touchpad scroll (not tried), a second monitor and a CJK IME (neither present). The check found a half-drawn status digit, a `web_demo` bug (a bound slice rewritten in place, e6ae826), fixed and confirmed by the same person. Linux X11 under WSLg (Weston's window manager): seen, decorations, the close button, Alt+F4, a drag-resize that keeps animating, a Slider outside the window, 3 rows a notch; the window is small, because WSLg publishes no `Xft.dpi` (scale 1 on a 225% screen). Not seen: keys and a dead or compose key (WSLg's X server stopped answering mid-check: a new `xclock` was disconnected at once; to redo after a `wsl --shutdown`). Still for a person (01M8QSBEB): A CJK IME: the candidate window sits at the caret, only the
  commit inserts, and the preedit is underlined in the field at the caret and the candidate window sits under it. A second monitor at another scale. Held
  keys across alt-tab return to none. A Slider dragged outside the window keeps following. A touchpad scroll
  is smooth and a wheel notch is the system's lines per notch. A drag-resize keeps animating. On Linux X11, which wgz has now: the same list on a real desktop with a window manager (decorations, the close button, Alt+F4, a second monitor,
  a drag-resize, `Xft.dpi` at another scale), and a compose or dead key typed into a TextInput. On macOS and Wayland, when wgz has
  those windows: the same list, and the window has decorations under GNOME on Wayland.
