# prism desktop window host — a pixel window on Linux, macOS and Windows

`[candidate]` — promotes to `[built]` when `web_demo` runs in a desktop window on Linux. A Projection 2
pixel host over `PixelSession` (`rendering-projections.md` "Pixel hosts"), not native widgets (Projection 3,
§3 there). Two decisions in it are Scott's and are marked **Open**.

**Problem.** A prism program that shows a framebuffer (the FPGA emulator front end) has a browser host and
no desktop one. On a hosted OS `Mode.window` rasterizes once and prints a summary or a PPM
(`run_app.zig` `runWindow`); the Win32 arm is `.native`, OS widgets. A terminal cannot show a pixel.

**Forces.**
- What the host must supply is small and already specified: a window, a present of `0x00RRGGBB` words by
  damage rect, a frame opportunity with a monotonic time, physical keys as the W3C `code` set, committed
  text with the platform's IME placed at `textAnchor`, the pointer stream of `pointer-model.md`, and the
  display scale. Everything else is `PixelSession`.
- prism has no C. The library and `prism_web` link nothing; `prism_terminal` uses `std` alone; only
  `prism_c` needs libc.
- The per-OS surface behind those few needs is wide:
  - *Wayland.* The wire protocol can be spoken without libwayland, but keys arrive as evdev codes plus an
    xkb keymap to interpret for text, GNOME provides no server-side decorations (a client draws its own or
    uses libdecor), IME is text-input-v3, and fractional scale is two more protocols.
    ([wl_keyboard](https://wayland.app/protocols/wayland#wl_keyboard),
    [text-input-v3](https://wayland.app/protocols/text-input-unstable-v3),
    [fractional-scale](https://wayland.app/protocols/fractional-scale-v1))
  - *X11.* The core protocol is small and has been written by hand in Zig
    ([zigx](https://github.com/marler8997/zigx)), and it reaches Wayland desktops through XWayland. Its IME
    is XIM, a large protocol the C toolkits reach through Xlib; scale is one `Xft.dpi` resource; a
    fractionally scaled XWayland window is upscaled.
  - *AppKit.* Reachable from Zig through the Objective-C runtime
    ([zig-objc](https://github.com/mitchellh/zig-objc)); IME is a dozen `NSTextInputClient` methods on a
    view class built at run time.
- SDL3 covers all of it: zlib-licensed, which the FSF lists as GPL-compatible; scancodes are USB HID
  usages, the set `Key` respells; committed text and the IME candidate area
  (`SDL_EVENT_TEXT_INPUT`, `SDL_SetTextInputArea`); a software window surface presented by rects with
  optional vsync; pixel density and display scale; wheel and automatic mouse capture; X11 and Wayland from
  one binary. Its costs: a C dependency built from source (a Zig build port exists,
  [castholm/SDL](https://github.com/castholm/SDL), whose head now requires Zig 0.17, so a 0.16 project pins
  an older tag) or a system package (this box has only SDL2's runtime); libdecor wanted on GNOME; libc in
  whatever links it.
  ([license](https://www.libsdl.org/license.php),
  [zlib on the FSF list](https://www.gnu.org/licenses/license-list.html#ZLib),
  [high DPI](https://wiki.libsdl.org/SDL3/README-highdpi),
  [SDL_SetTextInputArea](https://wiki.libsdl.org/SDL3/SDL_SetTextInputArea),
  [SDL_UpdateWindowSurfaceRects](https://wiki.libsdl.org/SDL3/SDL_UpdateWindowSurfaceRects),
  [Wayland notes](https://wiki.libsdl.org/SDL3/README-wayland))
- A macOS binary cannot be linked from Linux on either route: Zig ships no AppKit stubs and Apple's SDK
  terms keep it on Apple hardware (the SDL port refuses the cross-build for that reason).
- What this box can observe: it is WSL2 with WSLg (a Wayland and an X socket) and has `Xvfb`. A real X
  server is available headless; a Mac is not.
- No pure-Zig windowing library covers Wayland, X11 and AppKit with IME on Zig 0.16 (zin: X11, Win32,
  macOS, Zig 0.17, no Wayland; the others wrap C).

**Chosen shape: a platform-free `DesktopApp` that owns the session and every decision, behind a narrow
`Shell` a platform layer implements. The first shell is the open decision; the core is the same for any.**

1. **The split is the browser host's.** `backends/desktop_core.zig` is to a desktop shell what
   `web_core.zig` is to `web.zig`: plain host-tested functions over a `PixelSession`. `DesktopApp` takes
   `ShellEvent`s (resize with scale, key by HID usage with repeat and mods, text commit, pointer, wheel,
   focus, expose, close request, hidden and shown) and calls back through `Shell`
   (`present(pixels, w, h, rect)`, `setTextInput(?caret_rect)`, `setCapture(bool)`, `setTitle`,
   `waitEvent(deadline)`, `refreshInterval()`, `now()`). The shell holds no policy and no prism state. The
   module is `prism_desktop`.

2. **Entry: `Mode.window`, the mode the browser already uses for the same thing.** `Options.window_sink`
   becomes optional. Null opens the interactive window when a desktop shell is built in and is `.summary`
   as today when none is; a named sink is always render-to-buffer, so tests and the PPM dump are unchanged.
   The Win32 arm does not share it: `.native` stays OS widgets. `prism_app` imports `prism_desktop` only
   when the build selects a shell (`-Ddesktop=<shell>`, default none), the comptime gate `prism_win32`
   already has, so no existing module gains a dependency by default. `prism_tree_run` reaches the window
   through the same mode when `libprism_c` is built with the option.

3. **The loop is the blocking form of the shared frame.** `loop { wait; translate events; frame(now);
   present if painted }`. With an `on_tick` the wait ends at the next frame opportunity: the display's
   refresh, by vsync where the shell grants it and by a monotonic timer at `refreshInterval()` otherwise
   (60 Hz when unknown). Without one it waits for an event. There is no opportunity while the window is
   hidden or minimized, as in a hidden tab. The tick's `Instant` is the shell's monotonic clock.

4. **Present by damage.** The shell copies `damage()` from the session's buffer to the window and flushes
   that rect; an expose presents the whole buffer without a repaint, because the buffer is always
   complete.

5. **Keys.** `Key.hidUsage()` joins `web_core.key_codes` as a table that cannot compile with a key missing,
   and the two are pinned equal in order by a test. A key event is an edge through `keyEdge`; an unconsumed
   `down` or `repeat` is translated by the core from the shell's layout-mapped key and mods into the
   existing `u21` vocabulary. While a text control is focused the core asks the shell for text input and
   does not translate printable keys, so text enters once, as committed scalars, through the same routine
   `WebApp.text` uses (hoisted to `PixelSession.text`). The shell's composition events are not forwarded.
   Each frame the caret rect goes to `setTextInput`, converted from surface pixels to the shell's units.
   An Escape nothing claims does nothing: a window is closed by its close request, which sets the quit
   flag. `Options.quit_keys` is the terminal's.

6. **Scale.** The session works in device pixels. A resize event carries the pixel size and the display
   scale in thousandths; `PixelSession.resizeScaled(w, h, scale_milli)` holds the rule `WebApp.resize` has
   now (box model by `scaledFor`, the bitmap face at the rounded integer scale) for both hosts. Pointer
   positions are converted to pixels before the router sees them. The first size is `Options.width` by
   `height` cells at the face's cell size.

7. **Pointer.** Buttons, motion and wheel become `PointerInput` (`pointer-model.md` item 8); `setCapture`
   follows the router's `captured`; focus loss is `hostFocus(false)`, which cancels the pointer and
   releases held keys.

8. **One window.** One `runApp` is one window and one session. A second window is a second session, which
   nothing here prevents and nothing here designs.

**Open: the first shell (D1).** Recommended: **SDL3**, as `backends/desktop_sdl.zig`, fetched as a lazy,
hash-pinned `build.zig.zon` dependency only when `-Ddesktop=sdl3` is given, with `-Dsdl3-system` to link a
system copy instead.
- *Why.* The task's requirements include committed text through the platform IME and HiDPI on Linux and
  macOS. SDL3 meets them on X11, Wayland, macOS and Windows with one shell of a few hundred lines. The
  direct route meets them only after three shells, of which the X11 one cannot have an IME short of XIM, and
  the Wayland and AppKit ones cannot be exercised on this box. The split in item 1 bounds what the choice
  commits: the tree's own code stays Zig, the default build and every existing module stay free of C, and
  a direct shell later replaces one file.
- *What it costs.* prism's first C dependency, opt-in. A gate leg that needs the dependency fetched once
  into Zig's cache. libc in a program that opens a window. A pin to re-verify at each Zig upgrade.
- *The alternative is a value, not an error:* no C in the tree at all, even behind a flag. Then the order
  is the X11 wire protocol first (pure Zig, gate-tested against `Xvfb` with `GetImage` and XTEST, reaching
  Wayland desktops through XWayland), with layout text from the core keymap, no IME, and integer scale from
  `Xft.dpi`; AppKit second; native Wayland last. The emulator front end, which needs edges and a
  framebuffer and no IME, is served by the first step alone.
- *The deciding variable* is whether "prism contains no C" outranks platform IME, native Wayland and
  fractional scale on the first desktop host.

**Open: which platform is proven first (D2).** Recommended: Linux first (both display servers are on this
box), Windows through the same shell where D1 is SDL3, and macOS as a hands-on task run on a Mac, since
neither route can build or run it here. The deciding variable is whether a Mac is available to build on.

**Rejected.**
- **GLFW, sokol_app.** No software present (they hand out a GPU context) and character callbacks without a
  committed-text and candidate-area interface.
- **minifb, RGFW.** A software framebuffer and no documented IME; they solve the part that is already easy.
- **A desktop shell with its policy inside it.** The browser host's lesson: what sits behind exports is
  host-tested, and what sits in the page is not.
- **A new `Mode`.** `.window` already means "the pixel session, presented" on wasm. A second name would
  make a program choose its mode by target.
- **Quit on Escape**, the terminal arms' rule. A window has a close request, and an emulator uses Escape.
- **Drive the window from the C ABI's pixel seam with a C# shell.** That is the embedding mode
  (`c-abi.md` §9c), where the host owns the window; a Zig program calling `runApp` owns none.

**Invariants.**
- The shell holds no prism state and makes no routing decision.
- No module gains a link dependency unless the build names a shell.
- The frame is tick, quit check, gate, raster, present, in that order, and a present happens only for a
  painted frame or an expose.
- Text enters once: as committed scalars while a text control is focused, as translated keys otherwise.
- `Key`'s HID table and the browser's `code` table name the same keys in the same order.

**What each tier can prove.**
- *Host tests, core against a recording fake `Shell`.* A first frame presents the whole surface and an idle
  one presents nothing; an Image-only frame presents its damage rect; an expose presents whole without a
  session frame. A HID usage reaches `on_key_edge` and an unknown usage reaches nothing. With a TextInput
  focused, a text commit inserts once and the same key's `down` is not translated; with a Button focused it
  is. `setTextInput` gets the caret rect while a text control is focused and null otherwise. A resize at
  scale 2000 doubles the cell size. A close request makes the next frame `quit`. With no `on_tick` the wait
  has no deadline; with one it is the refresh interval; hidden, none. Focus loss after a `down` delivers
  one `up`. Sabotages: present unconditionally; translate while text is focused; skip the release.
- *The shell, headless.* Under SDL3's dummy video driver (to confirm in the build's first step) or, for an
  X11 shell, `Xvfb`: pushed key and mouse events reach the session, and the presented surface equals
  `pixels()` in the damage rect.
- *Hands-on, each recorded seen or not seen.* A CJK IME (fcitx5 or ibus; macOS): the candidate window sits
  at the caret, only the commit inserts, and whether the preedit string is visible anywhere. A HiDPI
  display and a fractional scale. GNOME on Wayland: the window has decorations. Held keys across alt-tab
  return to none. A Slider dragged outside the window keeps following. A touchpad scroll is smooth and a
  wheel notch is three lines.
