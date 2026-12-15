//! `runApp` — the multi-projection entry point (the `prism_app` module). The founding thesis ("one
//! retained tree, many projections per node") made a *runtime* option: the SAME prism program runs in a
//! terminal, as a graphical (framebuffer) window, as native OS widgets, or as a cap-gated agent tree —
//! chosen by a `--mode` flag, NOT a build-time fork. The author writes the tree once (a `buildTree` fn)
//! and never names a backend.
//!
//! Why this lives in the backend layer (NOT `prism.zig`): it references the backend modules
//! (`prism_terminal`, `prism_win32`, the framebuffer present), so putting it in the platform-free core
//! would give the core a hard dep on a backend and break the freestanding-safe guarantee. `runApp` is a
//! backend-layer convenience, exactly like `terminal.run` — an app `@import("prism_app")` separately.
//!
//! Comptime-gating: each backend is reachable only on a target that supports it. `win32` is `@import`ed
//! only when `builtin.target.os.tag == .windows` (it `@compileError`s elsewhere), so a Linux/macOS build never
//! pulls the Windows-only module. The host TTY (`prism_terminal`, hence `std.posix`/`std.os.windows`) is
//! available on the hosted OSes; it is `@import`ed only when `builtin.target.os.tag != .freestanding`, the same
//! shape as `win32`. On freestanding (Enix) the `terminal` mode instead drives `prism.enix_term` — the
//! in-place diff-present TUI driver — through caller-supplied I/O (`Options.enix_terminal`): this file
//! stays platform-free (no `ulib`, no syscalls), so the freestanding app supplies the write/readByte
//! fd-wiring and its own static front/back `Surface` storage (Enix prism apps run allocator-free), the
//! same shape `enix_term.zig`'s own doc comment describes and `prismtui.zig` demonstrates. (Landed
//! 01M0TM9H8 — the Enix arm was previously a stub; `enix_term.zig` existed but `runApp` never wired it.)
//!
//! On wasm (the browser host, `prism_web`; rendering-projections.md "Pixel hosts" item 8) `runApp` builds
//! the tree, registers the instance's one `PixelSession` with `prism_web` and returns: `main` returning is
//! not exit, the page drives the frames through the module's exports. `Options.mode` defaults to the
//! target's interactive projection (`default_mode`: `.window` on wasm, `.terminal` elsewhere); on wasm
//! `.terminal` and `.native` are `error.Unsupported` and `.semantic` writes the projection through the
//! page's `log`. `prism_terminal` is not imported on wasm. Because `runApp` returns while the session lives
//! on, every pointer `Options` borrows (`ring`, `overlay`, `quit_requested`, `focus_items`/`focus_from`'s
//! slice, `theme`/`look` data) must have static or heap lifetime on wasm, never `main`'s stack.
//!
//! See rendering-projections.md and TODO.md §"Multi-projection entry point".

const std = @import("std");
const builtin = @import("builtin");
const prism = @import("prism");

// `prism_terminal` needs a hosted TTY (`std.posix`/`std.os.windows` underneath `term_posix`/
// `term_windows`) — unavailable on a freestanding target (no OS to back it; `std.heap.page_allocator`
// hits the same wall below). Importing it unconditionally would break every freestanding build, so gate
// the `@import` itself, the same shape as `win32`. `void` on freestanding ⇒ the `.terminal` arm below
// never references it there (it drives `prism.enix_term` instead — see the module doc comment).
const terminal = if (builtin.target.os.tag == .freestanding or builtin.target.cpu.arch.isWasm()) void else @import("prism_terminal");

// The browser host: the wasm32 shell over the one registered `WebApp`. `void` everywhere else, so no other
// target reaches the module (its body `@compileError`s off wasm32).
const web = if (builtin.target.cpu.arch.isWasm()) @import("prism_web") else void;

// The win32 backend is Windows-only (its body `@compileError`s on any other target). Importing it
// unconditionally would break every non-Windows build, so gate the `@import` itself on the target OS.
// `void` on non-Windows ⇒ the `native` arm below is a stub there.
const win32 = if (builtin.target.os.tag == .windows) @import("prism_win32") else void;

// The desktop window host (desktop-host.md): the build imports `prism_desktop` into this module only
// under `-Ddesktop=wgz`, and `prism_build_options` says so, so the default build never names it (or wgz).
// Only a hosted OS reads the options module: Enix roots its own module here with `prism` alone (no build
// options), and a freestanding target has no desktop host, the same gate the win32 arm has.
const hosted_os = switch (builtin.target.os.tag) {
    .windows, .linux, .macos => true,
    else => false,
};
const build_options = if (hosted_os) @import("prism_build_options") else struct {
    pub const desktop_wgz = false;
};
const desktop_wgz = build_options.desktop_wgz;
const desktop = if (desktop_wgz) @import("prism_desktop") else void;
const desktop_shell = if (desktop_wgz) @import("desktop_shell") else void;
/// Whether this build opens an interactive desktop window for `.window` (`-Ddesktop=wgz` on a hosted OS);
/// otherwise `.window` with no named sink prints the summary.
pub const has_desktop_window = desktop_wgz;
comptime {
    if (desktop_wgz) _ = desktop; // referenced so `-Ddesktop=wgz` really analyzes the import
}

/// The presentation projection to drive the one tree through. The *render* modes (`terminal`/`window`)
/// rasterize the SAME cell `Surface` two ways; `native` delegates to the OS widgets; `semantic` is the
/// cap-gated agent projection that rides alongside any of them (it's offered as a standalone mode here so
/// a headless agent harness can pick it, but a real app typically exposes it over a channel).
/// The mode a program gets when it names none: the target's interactive projection.
pub const default_mode: Mode = if (builtin.target.cpu.arch.isWasm()) .window else .terminal;

/// The face the browser host paints with. The bitmap face is scaled by the device pixel ratio's integer
/// part; a program with its own metrics or a baked atlas names it here.
pub const Font = union(enum) {
    bitmap,
    metrics: prism.pixel_surface.FontMetrics,
    atlas: *const prism.glyph_atlas.GlyphAtlas,
};

pub const Mode = enum {
    terminal, // cell Surface → ANSI over the host TTY (prism_terminal.run)
    window, // cell Surface → pixels via a bitmap font (framebuffer.present)
    native, // OS-drawn widgets (prism_win32; Windows only)
    semantic, // the cap-gated semantic tree (agent projection)

    pub fn parse(s: []const u8) ?Mode {
        return std.meta.stringToEnum(Mode, s);
    }
};

/// What the host `window` mode does with the pixels it rasterizes. On a real OS there's no compositor to
/// hand them to, so the present is *render-to-buffer*: the cell Surface becomes a `Framebuffer` and we
/// either keep it in-process (the test path) or dump it as a PPM to stderr (so the mode is observable
/// from a shell). On Enix this is where the M1 windowed-pixel present hooks in.
pub const WindowSink = enum {
    summary, // a one-line summary of the rasterized buffer's extent
    ppm, // a PPM image dump to stderr (`2> out.ppm`)
    pixel, // M1-A: rasterize through the prism PixelSurface backend (truecolor, theme-resolved) — the
    // Enix windowed-PIXEL present path, host-exercised. The convergence point for the TTF atlas +
    // the TitleBar chrome (rendering-projections.md §2). Emits the same one-line summary as `summary`.
};

pub const Options = struct {
    /// The mode to run when no `--mode` flag is supplied (or `args` is null, e.g. freestanding/Enix).
    /// Defaults to `default_mode`. On wasm32-wasi the flag is parsed from `args` too; on wasm32-freestanding
    /// there is no argv and `mode` is used verbatim.
    mode: Mode = default_mode,
    /// The process args to parse a `--mode {terminal,window,native,semantic}` flag from. Pass
    /// `init.args` from a `main(init: std.process.Init.Minimal)` (the capability-passed args). Null
    /// ⇒ no flag parse, `mode` is used verbatim (a test or a fixed-projection / freestanding embed).
    /// Ignored on freestanding (the dispatch is comptime-split before the parse; `mode` is used verbatim
    /// there — same shape as `enix_terminal`'s hosted-side ignore).
    args: ?std.process.Args = null,
    /// The cell grid the non-terminal render modes lay the tree out on (`terminal` queries the real TTY).
    /// On freestanding Enix, the `.terminal` arm instead derives its geometry from `enix_terminal.back`
    /// (the two caller-supplied Surfaces are the source of truth there, not this field) —
    /// `runEnixTerminal` returns `error.EnixTerminalGeometryMismatch` if `width`/`height` disagree with
    /// `back.w`/`back.h`, so a mismatched caller fails loud instead of silently laying out wrong.
    width: u16 = 60,
    height: u16 = 20,
    /// Focus order for the `terminal` and `native` modes (Tab/arrows; native routes WM_CHAR/arrow-VKs
    /// through the same ring, so cell-composite controls are typeable there too — win32 `setFocusRing`).
    /// Usually empty when the tree is built inside `runApp` (the focus pointers live in the freshly-built
    /// tree, so use `focus_from` instead); a fixed-projection embed can pass them directly.
    focus_items: []const *prism.Control = &.{},
    /// Resolve the `terminal` focus order FROM the built root (the focus pointers live inside the tree
    /// `buildTree` just allocated). When set, it takes precedence over `focus_items`. The returned slice
    /// must outlive the loop (it points into the tree).
    focus_from: ?*const fn (*prism.Control) []const *prism.Control = null,
    /// Share the caller's OWN `FocusRing` (`.terminal`/`.native`; `.window` on wasm keeps the pointer, so it
    /// must outlive `runApp`) instead of building a fresh local
    /// one from `focus_items`/`focus_from` (BUG-2/BUG-5, cabi review 01M1SQ5S3P) — forwarded to
    /// `terminal.RunOptions.ring`; `.native` uses it directly in place of its own local ring. `null`
    /// (default): unchanged historical behavior.
    ring: ?*prism.FocusRing = null,
    /// The overlay/z-layer floating above the main tree (a ContextMenu cascade, a Popup, the Repl
    /// completion popup) — forwarded to `terminal.RunOptions.overlay` for `.terminal` mode (see that
    /// field's doc for the compositing + dirty-forcing + topmost-first-key-routing contract it gets).
    /// `null` (default): nothing floats. `.semantic` projects it too — its entries float after the root
    /// in the agent face (Enix's semantic-ui.md "What floats above the tree"). `.native` takes it as well
    /// (01M28MT3F), but does not COMPOSITE it: its floating surfaces are OS objects, so it RECONCILES
    /// the layer into owned native surfaces — one per entry, realized by kind (an OS menu, the
    /// non-activating completion shell, the tracking tooltip, an owner-draw shell) — with the layer as
    /// the one source of open-state in both directions, including every view-originated close
    /// (rendering-projections.md §3a; `win32.Window.setOverlay`). `.window` on wasm hands it to the page's session (static or heap lifetime); other `.window`
    /// hosts ignore it, since they do not render interactively at all. (01M28K3PP: previously `prism_tree_run` had no field to
    /// forward an overlay through at all, so a C ABI caller's `prism_tree_overlay_push` rendered only in
    /// the headless seam, never in a real terminal run.)
    overlay: ?*prism.OverlayLayer = null,
    /// Cap-set the `semantic` projection is rendered against (an agent's held caps).
    caps: prism.CapSet = .{},
    /// What `window` mode does on a hosted OS. Null (default): open the interactive window when the build has
    /// the desktop host (`-Ddesktop=wgz`, desktop-host.md), else `.summary`. A named sink is always
    /// render-to-buffer (a one-line summary, a PPM image; both on stderr, as `std.debug.print` writes), so a test or a dump is unchanged.
    window_sink: ?WindowSink = null,
    /// Window title for `native` mode. Ignored on wasm: the page owns `document.title`.
    title: []const u8 = "prism",
    /// The browser host's themes and looks (`.window` on wasm; every other target ignores them). `theme`
    /// null is `prism.theme.system_native` (the host's own colours, the native look); `policy` picks the native
    /// or cell look; `font` the face. The hosted `.terminal` arm takes it too, null being `prism.theme.system`
    /// there (the terminal's own colours), as do the render-to-buffer `.window` sinks (`renderToFramebuffer` / `renderToPixelSurface`); only the Enix arm, which owns its surfaces, keeps `prism.theme.default` as its identity.
    theme: ?prism.Theme = null,
    policy: prism.pixel_surface.BackendPolicy = .{},
    font: Font = .bitmap,
    /// Per-iteration app hook for the `terminal` and `native` loops (socket drains, keepalive cadences —
    /// see `prism_terminal.RunOptions.on_tick`, whose contract this forwards; native fires it from the
    /// sync timer's WM_TIMER before the dirty-control push). The browser host fires it once per display
    /// frame, before the quit check and the dirty gate, with the page's frame timestamp as `tick.now`.
    on_tick: ?*const fn (ctx: ?*anyopaque, tick: prism.Tick) void = null,
    tick_ctx: ?*anyopaque = null,
    /// Host-first key hook for `terminal` mode, both arms (hosted and Enix), forwarded to the shared input pump
    /// (`terminal.RunOptions.on_keystroke`/`key_ctx`). `null` (default) = unchanged historical routing. Ignored by every other mode.
    on_keystroke: ?*const fn (ctx: ?*anyopaque, ks: prism.Keystroke) bool = null,
    key_ctx: ?*anyopaque = null,
    /// Host-first physical key-edge hook for the pixel hosts: `PixelSession.Config.on_key_edge` /
    /// `key_edge_ctx`, offered every key `down` before the focused control's `on_key_edge`. A terminal
    /// has no key release and reports plain keys as text, so `.terminal` (both arms) offers this hook, and
    /// the focused control's `on_key_edge`, only the keys that arrive with modifiers (Ctrl/Shift/Alt+arrow,
    /// Alt+letter, ...), each as a `down` and an immediate `synthetic` `up`; see
    /// `terminal.RunOptions.on_key_edge`.
    on_key_edge: ?*const fn (ctx: ?*anyopaque, edge: prism.KeyEdge) bool = null,
    key_edge_ctx: ?*anyopaque = null,
    /// Caller-owned "please end the loop" flag (the C ABI's `prism_tree_request_quit` — c-abi.md
    /// §10a): checked at the top of every `.terminal` iteration, hosted and Enix alike (after `on_tick`); `.native` mode
    /// wraps `on_tick` to poll it and close the window when set. `null` (default) = no external quit
    /// path, unchanged behavior. On wasm the pointer outlives `runApp`: static or heap, not `main`'s stack.
    quit_requested: ?*const bool = null,
    /// `terminal` mode on freestanding Enix (see the module doc comment and `EnixTerminal`). Required
    /// when `mode == .terminal` resolves on a freestanding target — `runApp` returns
    /// `error.MissingEnixTerminal` otherwise. Ignored on every hosted target.
    enix_terminal: ?EnixTerminal = null,
    /// `.terminal` mode, both arms: an arrow never moves focus (Tab/Shift-Tab do). `false` (default): it is
    /// offered to the focused control's `on_keystroke`, then the text-caret and radio-group rules
    /// (`FocusRing.handleArrow`); a decline is dropped. `true`: it goes to the focused control's `on_keystroke`
    /// alone, like any other key (no caret or radio rule), for a program whose one control owns
    /// the arrows (prismsh-TUI's Repl history recall, 01M0TMZ71). Ignored outside `.terminal` mode; the C ABI's
    /// `PrismRunOptions.raw_arrows` rides it.
    raw_arrows: bool = false,
    /// Extra raw bytes that quit the loop, forwarded to the shared input pump of both `.terminal` arms
    /// (hosted: `terminal.RunOptions.quit_keys`). A lone Escape quits on BOTH arms
    /// UNLESS the focused control (or `on_keystroke`) claims it — never unconditionally (01M0VHVAX: this
    /// used to say "ALWAYS quits", which RISK-2's fix (`routeLoopKey`) falsified on the
    /// freestanding side alone; both arms now run `enix_term.pumpInput`, which offers a lone Escape to
    /// `opts.on_keystroke` then the `FocusRing` FIRST, the same code, so the two arms agree by construction). This field is only the ADDITIONAL-keys set for
    /// an UNCONSUMED key; the decoder's no-continuation Escape resolution itself is not gated by it on
    /// either arm.
    ///
    /// Default `&.{}` (Escape-only) on PURPOSE — the opposite of `terminal.zig`'s own historical default
    /// (`&.{ 'q', 3 }`) — so the two `.terminal` arms agree by default: `runApp`'s doc comment (module
    /// header, above) says the SAME tree "runs... chosen by a `--mode` flag, NOT a build-time fork", but
    /// before this field existed a hosted build silently inherited `terminal.runOpts`'s bare-struct
    /// default while the freestanding arm was hardcoded Escape-only — so a prismsh-shaped app (one whose
    /// input line must be able to TYPE the letter `q`, 01M0TMZ71) would work on Enix and silently break
    /// the instant it was built for a hosted target through this SAME entry point. A caller that wants
    /// the old `q`/Ctrl-C convenience (a demo with no text input) opts in explicitly:
    /// `.quit_keys = &.{ 'q', 3 }`.
    ///
    /// Ctrl-C (byte 3) is dead by default too, not just `q`: stricter than `terminal.zig`'s own app-level convention, on purpose,
    /// so a hosted build and an Enix build of one program agree (NIT-6, 01M0VHVAX). It is one opt-in away
    /// (`.quit_keys = &.{3}`).
    quit_keys: []const u8 = &.{},
    /// Opt-in mouse for the `.terminal` mode, hosted and Enix alike: the loop turns on button-event
    /// reporting in SGR encoding (DECSET 1002 and 1006), decodes the reports into a `PointerRouter` over
    /// the tree (press, drag, release, one line per wheel detent) and turns reporting off on every exit.
    /// Off by default because reporting takes the terminal's own text selection. `caps` is the cap-set a
    /// pointer hook is handed. The Enix arm writes the enable bytes through its `Io`, so set it only for a
    /// console that reports a mouse.
    mouse: bool = false,
};

/// I/O + storage `runApp`'s freestanding `.terminal` arm drives `prism.enix_term.present` through. This
/// file is platform-free (no `ulib`, no syscalls) and Enix prism apps hold static, allocator-free cell
/// storage rather than the heap-backed Surfaces `prism_terminal.runOpts` allocates for itself — so unlike
/// the hosted path, the app supplies both the fd-wiring (`prismtui.zig`'s old `writeIo`/`readByteIo`,
/// hoisted here) AND the two same-`width`×`height`-sized Surfaces to diff between.
pub const EnixTerminal = struct {
    io: prism.enix_term.Io,
    front: *prism.Surface,
    back: *prism.Surface,
    /// Caller-owned "force a full repaint next frame" flag (RISK-2, 01M0VHVAT) — same caller-owned-
    /// storage pattern as `front`/`back` above. `runEnixTerminal` reads/writes THIS SAME location every
    /// iteration (never a private copy), so code running OUTSIDE the loop through the same `tick_ctx`
    /// (prismsh.zig's `evalAndDrain`, after it re-arms raw mode following a canonical-mode
    /// `sh.evalLine` stint — BUG-3) can set it back to `true` and get a guaranteed full repaint on the
    /// VERY NEXT iteration: the seam that erases whatever canonical-mode ECHO painted directly over the
    /// frame while raw mode was off. `runEnixTerminal` sets it to `true` on entry, so the first frame paints in full
    /// whatever the pointee held.
    force_full: *bool,
};

/// Every error `runApp` / `runRoot` can return, on every target. A call site names it instead of inheriting an
/// inferred, target-dependent set, and the C ABI switches over it exhaustively.
pub const RunError = error{
    /// The mode has no projection on this target (`.native` off Windows, a hosted-only mode on Enix or wasm).
    Unsupported,
    /// `.window` with the desktop host built in, on a target with no window (or no display to open one on).
    NoWindowSystem,
    /// Enix `.terminal` mode without `Options.enix_terminal`.
    MissingEnixTerminal,
    /// `width`/`height` disagree with the `EnixTerminal` surfaces.
    EnixTerminalGeometryMismatch,
    /// The Enix loop's test seam: `Io` idled past its bound.
    EnixTerminalIdleExhausted,
    /// The browser host already holds a session.
    AlreadyRunning,
    /// The process arguments could not be read (`--mode` parsing).
    ArgsUnreadable,
    /// `--mode` was the last argument.
    MissingModeValue,
    /// `--mode` named no mode.
    UnknownMode,
    /// A pixel extent does not fit `usize`.
    Overflow,
    /// The desktop window or its GPU surface could not be made (`desktop_shell_wgz.Error`).
    WindowFailed,
    GraphicsUnavailable,
    UnsupportedSurfaceFormat,
    FrameFailed,
    /// The window title is not valid UTF-8.
    InvalidUtf8,
    /// `.native` could not make or realize its window or widgets.
    NativeWindowFailed,
    /// `.terminal`: standard input is not a terminal (or not a console).
    NotATerminal,
    /// `.terminal`: the terminal refused raw mode.
    TerminalSetupFailed,
    /// `runApp`'s `buildTree` returned an error other than out of memory; the error itself is the builder's to log.
    BuildFailed,
} || std.mem.Allocator.Error;

/// `runApp`'s builder is the app's own function over `anyerror`: out of memory stays, anything else is `BuildFailed`.
fn mapBuildError(e: anyerror) RunError {
    return if (e == error.OutOfMemory) error.OutOfMemory else error.BuildFailed;
}

/// Build the platform-free `*Control` tree (the WHOLE program — VM/Signals/handlers/semantic face) and
/// drive it through the chosen projection. The author writes the tree once; `runApp` picks the backend.
///
/// `buildTree` is a function that, given an allocator, returns the tree root. It owns the tree's storage
/// (typically a struct it allocates + wires in place); `runApp` does not free it (the program exits when
/// the loop ends). The signature is generic so the caller can pass any builder
/// (`fn(Allocator) anyerror!*Control`).
pub fn runApp(buildTree: *const fn (std.mem.Allocator) anyerror!*prism.Control, opts: Options) RunError!void {
    // `std.heap.page_allocator` does not exist on a freestanding target (no OS to back it — Zig demands
    // `std.options.page_size_max` there, which this repo never sets; referencing it, not just calling
    // it, is enough to fail the build). Every freestanding consumer builds its tree from static storage
    // and ignores this allocator (the `.terminal` arm below, the only mode wired for Enix today, never
    // allocates either), so a real value is unreachable — never dereferenced — there.
    const alloc: std.mem.Allocator = if (builtin.target.cpu.arch.isWasm())
        std.heap.wasm_allocator
    else if (builtin.target.os.tag == .freestanding)
        .{ .ptr = undefined, .vtable = undefined }
    else
        std.heap.page_allocator;
    const root = buildTree(alloc) catch |e| return mapBuildError(e);
    try runRoot(alloc, root, opts);
}

/// The hosted `.terminal` arm's `terminal.RunOptions`, each field forwarded from `opts` (a test reads the mapping
/// without a TTY).
fn terminalOptions(opts: Options) terminal.RunOptions {
    return .{
        .on_tick = opts.on_tick,
        .tick_ctx = opts.tick_ctx,
        .quit_keys = opts.quit_keys, // RISK-1: forwarded, not silently defaulted — see Options.quit_keys
        .on_keystroke = opts.on_keystroke,
        .key_ctx = opts.key_ctx,
        .on_key_edge = opts.on_key_edge,
        .key_edge_ctx = opts.key_edge_ctx,
        .raw_arrows = opts.raw_arrows,
        .quit_requested = opts.quit_requested,
        .ring = opts.ring, // BUG-2/BUG-5: share the caller's ring when given one
        .overlay = opts.overlay, // 01M28K3PP: composite + route keys through the overlay stack
        .mouse = opts.mouse,
        .caps = opts.caps,
        .theme = opts.theme,
    };
}

/// Drive an ALREADY-BUILT root through the chosen projection — the c-abi.md §1 extraction: `runApp` is
/// now just `buildTree` + this. A prebuilt root is exactly what the C ABI (`cabi.zig`'s `prism_tree_run`)
/// hands in: its tree is built incrementally through the C surface, never through a `buildTree` callback,
/// so it needs the dispatch half of `runApp` without the "build a tree from an allocator" half. Smuggling
/// a prebuilt root through `buildTree`'s `fn(Allocator) !*Control` shape via a global was the rejected
/// alternative (c-abi.md "Rejected": hidden state to satisfy a signature) — this extraction is the
/// signature fix instead. `alloc` is used only by the hosted `else` arm's `modeFromArgs` (when
/// `opts.args` is set) and `runWindow`'s render-to-buffer path; freestanding never references it (same
/// as `runApp` never did).
pub fn runRoot(alloc: std.mem.Allocator, root: *prism.Control, opts: Options) RunError!void {
    // Comptime-split the whole dispatch, not just the `.terminal` arm: on freestanding, `modeFromArgs`
    // (std.process.Args iteration → std.Io internals) and the hosted projections (`runWindow`/`runNative`/
    // `runSemantic` — std.debug/std allocation underneath) must never be ANALYZED, not merely never run —
    // lazy analysis walks every arm of a runtime switch, and those std paths fail to compile for a
    // freestanding target (same wall as `page_allocator` above; broke the -Dar9285probe user-ELF set).
    // The hosted half is the explicit `else` arm (not code after an early `return`) so the elision is
    // structural: a future hosted-only statement cannot be hoisted above the guard by accident.
    // UNCHANGED from `runApp`'s old inline body — this is a pure extraction, not a behavior change.
    // The wasm arm comes first: wasm32-freestanding is also `os.tag == .freestanding`, and must not fall
    // into the Enix terminal arm.
    if (builtin.target.cpu.arch.isWasm()) {
        try runWeb(alloc, root, opts);
    } else if (builtin.target.os.tag == .freestanding) {
        switch (opts.mode) {
            .terminal => try runEnixTerminal(root, opts),
            else => return error.Unsupported, // hosted-only projections; no compositor-side runApp arm yet
        }
    } else {
        const mode = if (opts.args) |a| (try modeFromArgs(alloc, a)) orelse opts.mode else opts.mode;

        switch (mode) {
            .terminal => {
                const focus = if (opts.focus_from) |f| f(root) else opts.focus_items;
                try terminal.runOpts(root, focus, terminalOptions(opts));
            },
            .window => try runWindow(alloc, root, opts),
            .native => try runNative(root, opts),
            .semantic => try runSemantic(root, opts),
        }
    }
}

/// The wasm arm: register the one session with the page's host. `.window` builds a `PixelSession` over the
/// tree and returns; the page drives it. A second call in one instance is `error.AlreadyRunning`.
fn runWeb(alloc: std.mem.Allocator, root: *prism.Control, opts: Options) RunError!void {
    // wasm32-wasi has an argv; wasm32-freestanding has none. Gated at comptime so the freestanding build
    // never analyzes the args iterator.
    const mode = if (builtin.target.os.tag == .wasi)
        (if (opts.args) |a| (try modeFromArgs(alloc, a)) orelse opts.mode else opts.mode)
    else
        opts.mode;
    switch (mode) {
        .window => {
            if (web.isRunning()) return error.AlreadyRunning;
            // The focus order: the caller's ring, else one built from `focus_from` / `focus_items`. The
            // ring outlives this call (the page drives the session after `main` returns).
            var ring = opts.ring;
            if (ring == null) {
                const items = if (opts.focus_from) |f| f(root) else opts.focus_items;
                const r = try alloc.create(prism.FocusRing);
                r.* = prism.FocusRing.init(items);
                ring = r;
            }
            const sc = pixelSessionConfig(opts, ring);
            const scale_bitmap = opts.font != .metrics;
            const app = try web.WebApp.init(alloc, root, .{ .session = sc, .scale_bitmap = scale_bitmap });
            errdefer app.deinit();
            try web.register(app);
        },
        .terminal, .native => return error.Unsupported,
        .semantic => {
            var sink = prism.SemanticText{};
            prism.semanticView(root, .{ .caps = opts.caps, .host_focused = true, .overlay = opts.overlay }, &sink);
            var out: [prism.SemanticText.REPORT_CAP]u8 = undefined;
            web.logSlice(.info, sink.report(&out));
        },
    }
}

/// The freestanding-Enix arm of `.terminal` mode — see `Options.enix_terminal`. Drives
/// `prism.enix_term.presentDiff` (gated on a `prism.FrameGate`'s dirty check) in a loop and takes its input through
/// `enix_term.pumpInput`, the SAME pump the hosted `terminal.zig` loop calls, so the arms cannot drift: keys decoded by the shared
/// `Decoder` route through `prism.routeLoopKey` (an overlay's key owner, then `on_keystroke`, then the
/// ring; an arrow by `FocusRing.handleArrow`), and an UNCONSUMED Escape returns control to the caller (this
/// dispatcher owns no ulib/syscall knowledge, so restoring the tty + exiting is the app's job). Quit is Escape-ONLY unless
/// `quit_keys` adds bytes (default none): a text-input consumer (prismsh-TUI, 01M0TMZ71) needs the letter 'q' to reach its
/// focused control as ordinary text. `ring`, `on_keystroke` and `quit_requested` apply here as they do on the hosted arm.
fn runEnixTerminal(root: *prism.Control, opts: Options) RunError!void {
    return runEnixTerminalImpl(root, opts, null);
}

/// An `Io`'s `readByte`, as the source `pumpInput` reads.
const EnixSource = struct {
    io: prism.enix_term.Io,
    pub fn readByte(self: *const EnixSource) prism.enix_term.ReadOutcome {
        return self.io.readByte(self.io.ctx);
    }
};

/// `runEnixTerminal` with a test seam: `max_idle_reads` bounds consecutive idle iterations (the first read of an iteration
/// idle) and then returns `error.EnixTerminalIdleExhausted`. `null` is the production behavior: a live terminal
/// legitimately idles at the prompt waiting on the next keystroke, and that must never auto-quit. A host test whose `Io`
/// can idle without ever producing a byte or `.quit` sets a small bound so it fails LOUD in well under a second instead
/// of pinning a core (the 2026-08-25 incident: three `zig build test` runs sat a hung test binary at 100% CPU for 45-50
/// minutes each).
fn runEnixTerminalImpl(root: *prism.Control, opts: Options, max_idle_reads: ?u32) RunError!void {
    const et_opts = opts.enix_terminal orelse return error.MissingEnixTerminal;
    // The Surfaces are the geometry source of truth here (see `Options.width` doc) — layout runs off
    // `back.w`/`back.h`, never `opts.width`/`opts.height`. A caller that sets those fields to something
    // other than the Surfaces it hands in gets a silently wrong layout with no diagnostic unless this is
    // checked; fail loud instead (NIT-7). RISK-3: `back` alone isn't enough — `presentDiff` swaps only
    // `.cells` between `front`/`back` (enix_term.zig), never `.w`/`.h`, so a front/back SIZE mismatch
    // would leave `back.cells` the shorter buffer under the larger `w`/`h` on every other swap — a
    // render indexing past the end. Check both dimensions against both surfaces.
    if (et_opts.back.w != opts.width or et_opts.back.h != opts.height or
        et_opts.front.w != opts.width or et_opts.front.h != opts.height) return error.EnixTerminalGeometryMismatch;
    const et = prism.enix_term;
    // The first frame paints in full whatever the caller left in the flag.
    et_opts.force_full.* = true;
    const focus = if (opts.focus_from) |f| f(root) else opts.focus_items;
    var local_ring: prism.FocusRing = undefined;
    const ring: *prism.FocusRing = if (opts.ring) |r| r else blk: {
        local_ring = prism.FocusRing.init(focus);
        break :blk &local_ring;
    };
    var st = et.InputState{ .dec = .{ .mouse = opts.mouse } };
    var router = prism.PointerRouter{ .buttonless_motion = false }; // a terminal reports no motion without a button
    const host = et.InputHost{
        .quit_keys = opts.quit_keys,
        .overlay = opts.overlay,
        .hook = if (opts.on_keystroke) |f| .{ .f = f, .ctx = opts.key_ctx } else null,
        .edge_hook = if (opts.on_key_edge) |f| .{ .f = f, .ctx = opts.key_edge_ctx } else null,
        .ring = ring,
        .router = &router,
        .root = root,
        .caps = opts.caps,
        .raw_arrows = opts.raw_arrows,
    };
    const source = EnixSource{ .io = et_opts.io };
    if (opts.mouse) et_opts.io.write(et_opts.io.ctx, et.mouse_on);
    defer if (opts.mouse) et_opts.io.write(et_opts.io.ctx, et.mouse_off);
    // RISK-1: a dirty-flag scheduler gates the expensive measure/arrange/render pass — an idle prompt
    // (nothing invalidated since the last frame) skips it entirely instead of redoing it at whatever
    // rate the outer loop turns. `et_opts.force_full` (caller-owned, see `EnixTerminal.force_full`'s
    // doc) is the override: set true on entry and again by BUG-3's repaint seam, it
    // forces a full paint EVEN WHEN the scheduler is otherwise idle — which means it must also force the
    // scheduler to actually render `back` first (see the `gate.begin` force in the loop below,
    // review batch 2 / 01M0VHVAT): `presentDiff` assumes `back` already holds a freshly rendered frame,
    // an assumption only the dirty-gated frame gate normally guarantees.
    var gate = prism.FrameGate.init(root, opts.overlay);
    const area = prism.Rect{ .x = 0, .y = 0, .w = et_opts.back.w, .h = et_opts.back.h };
    var idle_reads: u32 = 0;

    while (true) {
        if (opts.on_tick) |tick| tick(opts.tick_ctx, .{ .now = et_opts.io.now(et_opts.io.ctx) });
        // The caller's quit flag is checked AFTER the tick, as on the hosted arm: a tick that itself asks to quit ends the
        // loop on this iteration.
        if (opts.quit_requested) |qr| if (qr.*) return;
        // RISK-1 (review batch 2, 01M0VHVAT): `presentDiff` requires `back` to already hold a fully
        // rendered frame (enix_term.zig's own doc on `presentDiff`) — but the gate only
        // memsets+renders `back` when the tree is DIRTY; on an idle frame it returns false and leaves
        // `back` holding whatever the PREVIOUS swap left there. A `force_full` re-arm (BUG-3's repaint
        // seam) with the tree otherwise clean would then call `presentDiff` anyway (the `or` below) with
        // a stale `back`: clear the screen, blank `front`, diff blank-front against stale-back, swap —
        // the terminal goes blank (or shows two-frames-ago content) instead of repainting. Force the
        // scheduler dirty FIRST whenever a full present is coming, so `back` is always freshly rendered
        // before `presentDiff` reads it.
        // The gate (`prism.FrameGate`) is the frame half every loop shares: it publishes the surface size
        // as the overlay's bounds, folds an overlay change (01M28K3PP: an entry is not one of `root`'s
        // children, so it does not dirty the tree — this loop reads the layer's generation with its OWN
        // `overlay_seen`, RISK 10) and `force_full` (see the RISK-1 note above) into `invalidateAll`, and
        // runs the dirty passes.
        const dirty = gate.begin(area, et_opts.force_full.*);
        if (dirty) {
            @memset(et_opts.back.cells, .{});
            root.render(et_opts.back);
            // Composite the overlay stack over the freshly-rendered base — the SAME "main tree, then
            // overlays on top" order `OverlayLayer.render`'s doc comment mandates — only when `back` was
            // actually just (re)rendered; an idle frame's `back` already carries last frame's composite.
            if (opts.overlay) |layer| layer.render(et_opts.back, gate.sched.ctx);
        }
        if (dirty or et_opts.force_full.*) et.presentDiff(et_opts.io, et_opts.front, et_opts.back, et_opts.force_full) catch return error.EnixTerminalGeometryMismatch;

        // RISK-5: `.quit` from the source (EOF/unrecoverable error) ends the loop UNCONDITIONALLY — bypassing the
        // FocusRing entirely, unlike a genuine Escape KEY: a broken file descriptor is not a keypress any control gets a
        // vote on. It is also 01M0TM9H8's hang fix: a `FakeIo` whose scripted input runs dry reports `.quit` (not
        // `.idle` forever), so an exhausted test fixture terminates the loop.
        switch (et.pumpInput(&source, &st, host)) {
            .quit => return,
            .idle => {
                idle_reads += 1;
                if (max_idle_reads) |max| if (idle_reads >= max) return error.EnixTerminalIdleExhausted;
            },
            .more => idle_reads = 0,
        }
    }
}

/// Parse `--mode <x>` / `--mode=<x>` from the process args, ignoring everything else. Returns null when no
/// `--mode` is present (⇒ the caller's default applies). No args library: a hand walk so the dispatcher
/// stays dependency-light and the same shape can later run on a thin Enix arg vector.
fn modeFromArgs(alloc: std.mem.Allocator, args: std.process.Args) RunError!?Mode {
    var it = args.iterateAllocator(alloc) catch |e| return if (e == error.OutOfMemory) error.OutOfMemory else error.ArgsUnreadable;
    defer it.deinit();
    _ = it.next(); // argv[0]
    while (it.next()) |arg| {
        if (std.mem.eql(u8, arg, "--mode")) {
            const val = it.next() orelse return error.MissingModeValue;
            return Mode.parse(val) orelse error.UnknownMode;
        }
        if (std.mem.startsWith(u8, arg, "--mode=")) {
            return Mode.parse(arg["--mode=".len..]) orelse error.UnknownMode;
        }
    }
    return null;
}

/// `window` mode on the host: rasterize the cell render into an in-memory pixel `Framebuffer` (the EXACT
/// path the Enix M1 windowed present uses), then emit it. No compositor on a host OS ⇒ render-to-buffer.
fn runWindow(alloc: std.mem.Allocator, root: *prism.Control, opts: Options) RunError!void {
    const sink = opts.window_sink orelse {
        if (desktop_wgz) return runDesktop(alloc, root, opts);
        return renderWindowSink(alloc, root, opts, .summary);
    };
    return renderWindowSink(alloc, root, opts, sink);
}

/// The desktop arm of `.window`: a window over wgz, the session on this thread (desktop-host.md).
fn runDesktop(alloc: std.mem.Allocator, root: *prism.Control, opts: Options) RunError!void {
    var local_ring: prism.FocusRing = undefined;
    var ring = opts.ring;
    if (ring == null) {
        local_ring = prism.FocusRing.init(if (opts.focus_from) |f| f(root) else opts.focus_items);
        ring = &local_ring;
    }
    const cfg = desktop.Config{ .session = pixelSessionConfig(opts, ring), .scale_bitmap = opts.font != .metrics };
    const cell = switch (opts.font) {
        .bitmap => prism.pixel_surface.font8x8_metrics,
        .metrics => |m| m,
        .atlas => |a| blk: {
            var ctx: prism.pixel_surface.AtlasContext = .{ .atlas = a };
            break :blk prism.pixel_surface.atlasMetrics(&ctx);
        },
    };
    try desktop_shell.run(alloc, root, cfg, .{
        .title = opts.title,
        .width = @as(u32, opts.width) * cell.cellW(),
        .height = @as(u32, opts.height) * @max(cell.line_height, 1),
    });
}

/// `PixelSession.Config` from `opts`, for either pixel host.
fn pixelSessionConfig(opts: Options, ring: ?*prism.FocusRing) prism.PixelSession.Config {
    var sc = prism.PixelSession.Config{
        .theme = opts.theme orelse prism.theme.system_native,
        .policy = opts.policy,
        .ring = ring,
        .overlay = opts.overlay,
        .caps = opts.caps,
        .on_tick = opts.on_tick,
        .tick_ctx = opts.tick_ctx,
        .quit_requested = opts.quit_requested,
        .on_key_edge = opts.on_key_edge,
        .key_edge_ctx = opts.key_edge_ctx,
    };
    switch (opts.font) {
        .bitmap => {},
        .metrics => |m| sc.metrics = m,
        .atlas => |a| sc.atlas = a,
    }
    return sc;
}

fn renderWindowSink(alloc: std.mem.Allocator, root: *prism.Control, opts: Options, sink: WindowSink) RunError!void {
    // The PIXEL sink (M1-A): rasterize through the prism PixelSurface backend — the same present path the
    // Enix `window` arm drives (Control tree → cell render → CellAdapter → truecolor pixel buffer,
    // theme-resolved). On Enix the resulting pixel buffer is handed to the compositor window backing;
    // here (no compositor) we emit the one-line summary, the buffer host-exercised + test-inspectable.
    // No theme is the system theme (the host's colours), as on every hosted surface; a set theme is the program's.
    const theme = opts.theme orelse prism.theme.system;
    if (sink == .pixel) {
        var ps_store = try renderToPixelSurface(alloc, root, opts.width, opts.height, &theme);
        defer ps_store.deinit(alloc);
        // Not under `zig build test`: Zig 0.17's build runner prints any test step's stderr followed by a
        // "failed command:" line even when every test passes, which read as a flaky failure (01M93YM1Z).
        if (!builtin.is_test) std.debug.print(
            "prism window mode (host PixelSurface render-to-buffer): {d}x{d} cells -> {d}x{d} px ({d} pixels)\n",
            .{ opts.width, opts.height, ps_store.width, ps_store.height, ps_store.pixels.len },
        );
        return;
    }

    var fb_store = try renderToFramebuffer(alloc, root, opts.width, opts.height, &theme);
    defer fb_store.deinit(alloc);
    const fb = fb_store.framebuffer();

    // Output goes through `std.debug.print` (stderr) — the repo's example convention (see gallery/
    // projections); a PPM dump is still redirectable (`2>frame.ppm`). On Enix this whole arm is replaced
    // by the real windowed-pixel present (M1) — the framebuffer is handed to the compositor, not printed.
    switch (sink) {
        .summary => if (!builtin.is_test) std.debug.print( // see the pixel sink above (01M93YM1Z)
            "prism window mode (host render-to-buffer): {d}x{d} cells -> {d}x{d} px ({d} pixels)\n",
            .{ opts.width, opts.height, fb.width, fb.height, fb.pixels.len },
        ),
        .ppm => writePpm(fb),
        .pixel => unreachable, // handled above
    }
}

/// The reusable host render-to-buffer: lay the tree out on a `width×height` cell Surface, then blit it to
/// a freshly-allocated 32-bit `Framebuffer` with the built-in 8×8 font, rendered under `theme` and resolved through
/// `pixelThemeFromSys(theme, classic_system_colors)` (`presentThemed`): the SAME colour path a `PixelSession` takes, so a host
/// colour (`.default` / `sys_*` under the system theme) is the classic host set and a fixed theme its own palette. Returned owned
/// so a test can inspect the pixels. This is the cell↔framebuffer toggle's framebuffer half, host-exercised.
pub const RenderedFramebuffer = struct {
    pixels: []u32,
    width: u32,
    height: u32,

    pub fn framebuffer(self: *RenderedFramebuffer) prism.framebuffer.Framebuffer {
        // Built by `renderToFramebuffer` as exactly width*height pixels: the geometry check cannot fail.
        return prism.framebuffer.Framebuffer.init(self.pixels, self.width, self.height, self.width) catch unreachable;
    }
    pub fn deinit(self: *RenderedFramebuffer, alloc: std.mem.Allocator) void {
        alloc.free(self.pixels);
    }
};

pub fn renderToFramebuffer(alloc: std.mem.Allocator, root: *prism.Control, w: u16, h: u16, theme: *const prism.Theme) error{ Overflow, OutOfMemory }!RenderedFramebuffer {
    const font = prism.framebuffer.font8x8;
    const px_w: u32 = @as(u32, w) * font.cellW();
    const px_h: u32 = @as(u32, h) * font.cellH();
    const npix = try pixelCount(px_w, px_h);
    var surf = try prism.Surface.init(alloc, w, h);
    defer surf.deinit(alloc);
    surf.theme = theme;
    var sched = prism.Scheduler.init(root);
    _ = sched.frame(&surf, .{ .x = 0, .y = 0, .w = w, .h = h }); // first frame: tree starts dirty ⇒ paints

    const pixels = try alloc.alloc(u32, npix);
    var rf = RenderedFramebuffer{ .pixels = pixels, .width = px_w, .height = px_h };
    prism.framebuffer.presentThemed(&surf, rf.framebuffer(), font, prism.pixel_surface.pixelThemeFromSys(theme, &prism.theme.classic_system_colors));
    return rf;
}

/// `px_w * px_h` pixels, or `error.Overflow` when the count does not fit a `u32` (the pixel buffers' own index width: an
/// 8192x8192-cell render is 65536 x 65536 pixels, 2^32 of them). Checked before anything is allocated, on every target.
fn pixelCount(px_w: u32, px_h: u32) error{Overflow}!usize {
    return try std.math.mul(u32, px_w, px_h);
}

/// The M1-A windowed-PIXEL render-to-buffer: lay the tree out on a cell `Surface`, render it, then
/// rasterize that cell render into a truecolor `PixelSurface` via the `CellAdapter` (theme-resolved
/// colors, the `FontMetrics` glyphDraw hook — font8x8 today, a TTF atlas drops in without touching this).
/// This is the SAME path the Enix `window` arm drives (prismdemo's DualMode present): the pixel buffer is the
/// convergence point for the TTF atlas + the TitleBar chrome. `theme` is rendered under and resolved through
/// `pixelThemeFromSys(theme, classic_system_colors)`, as a `PixelSession` does. Returned owned so a test can inspect pixels.
pub const RenderedPixelSurface = struct {
    pixels: []u32,
    width: u32,
    height: u32,

    pub fn deinit(self: *RenderedPixelSurface, alloc: std.mem.Allocator) void {
        alloc.free(self.pixels);
    }
};

pub fn renderToPixelSurface(alloc: std.mem.Allocator, root: *prism.Control, w: u16, h: u16, theme: *const prism.Theme) error{ Overflow, OutOfMemory }!RenderedPixelSurface {
    // The pixel surface tiles the cell grid at the font's cell size (8×8): w*8 × h*8 pixels.
    const psx = prism.pixel_surface;
    const font = psx.font8x8;
    const px_w: u32 = @as(u32, w) * font.cellW();
    const px_h: u32 = @as(u32, h) * font.cellH();
    const npix = try pixelCount(px_w, px_h);
    // Lay out + render on a cell Surface (cell coordinates — the CellAdapter's coordinate contract).
    var surf = try prism.Surface.init(alloc, w, h);
    defer surf.deinit(alloc);
    surf.theme = theme;
    var sched = prism.Scheduler.init(root);
    _ = sched.frame(&surf, .{ .x = 0, .y = 0, .w = w, .h = h }); // first frame: tree starts dirty ⇒ paints

    const pixels = try alloc.alloc(u32, npix);
    @memset(pixels, 0);
    // The theme's pixel twin, with the classic host set for any host role: the derivation a `PixelSession` makes for the same theme.
    const pt = psx.pixelThemeFromSys(theme, &prism.theme.classic_system_colors);
    // `pixels` was just allocated as exactly px_w*px_h with pitch px_w: the geometry check cannot fail.
    var ps = psx.PixelSurface.wrap(pixels, px_w, px_h, px_w, .{ .theme = &pt, .metrics = psx.font8x8_metrics }) catch unreachable;
    // Wrap the already-rendered cell surface as a CellAdapter (the cell grid tiles `ps` exactly), then
    // flush: each cell → a truecolor glyph block in the pixel buffer, color-resolved through the theme.
    var adapter = psx.CellAdapter{ .ps = &ps, .surface = surf };
    adapter.flush();
    return .{ .pixels = pixels, .width = px_w, .height = px_h };
}

fn writePpm(fb: prism.framebuffer.Framebuffer) void {
    std.debug.print("P3\n{d} {d}\n255\n", .{ fb.width, fb.height });
    var y: u32 = 0;
    while (y < fb.height) : (y += 1) {
        var x: u32 = 0;
        while (x < fb.width) : (x += 1) {
            const p = fb.pixels[y * fb.pitch + x];
            std.debug.print("{d} {d} {d}\n", .{ (p >> 16) & 0xFF, (p >> 8) & 0xFF, p & 0xFF });
        }
    }
}

/// `native` mode: delegate to the OS widgets. Windows-only — on any other host it's a clear, loud stub
/// (the OS widget set doesn't exist), so the demo still cross-compiles everywhere. The focus order and
/// `on_tick` hook wire through exactly as in `terminal` mode: keys route via the same `FocusRing`
/// (typed input reaches cell-composite controls), the tick fires from the sync timer.
fn runNative(root: *prism.Control, opts: Options) RunError!void {
    if (builtin.target.os.tag != .windows) {
        // BUG-4 (cabi review 01M1SQ5S3P): this used to `std.debug.print` before returning — a stray
        // stderr write on a LIBRARY path (any `prism_c` caller on a non-Windows host hitting `native`
        // mode). `error.Unsupported` (→ PRISM_ERR_UNSUPPORTED at the C ABI) is already the diagnostic;
        // an embedding host doesn't want unsolicited output for a condition its own status check names.
        return error.Unsupported;
    }
    // No theme is the system theme (the OS's colours, live); a set theme is the program's, applied to islands, popups, the window
    // background and the OS's light / dark levers before the window is first shown (`win32.Window.openThemed`).
    var w = win32.Window.openThemed(opts.title, @as(i32, opts.width) * 8, @as(i32, opts.height) * 16, if (opts.theme) |*t| t else &prism.theme.system) catch |e| return nativeError(e);
    errdefer w.deinit(); // a failed present must not leak the window
    w.present(root) catch |e| return nativeError(e);
    // 01M28MT3F / rendering-projections.md §3a item 1: the layer drives, the view follows. `.native`
    // takes `Options.overlay` exactly as the terminal arms do — the window reconciles its native surface
    // set against it in `sync`, gated on the layer's change generation. A push opens a surface, a
    // pop/remove/clear closes it; there is no second opening API.
    if (opts.overlay) |layer| w.setOverlay(layer);
    const focus = if (opts.focus_from) |f| f(root) else opts.focus_items;
    // BUG-2/BUG-5: share the caller's ring (already correctly focused/positioned) instead of building a
    // second, independent one from `focus` when the caller supplied one.
    var local_ring: prism.FocusRing = undefined;
    const ring: *prism.FocusRing = if (opts.ring) |r| r else blk: {
        local_ring = prism.FocusRing.init(focus);
        break :blk &local_ring;
    };
    if (focus.len > 0) w.setFocusRing(ring);
    if (opts.quit_requested) |qr| {
        // Wrap the caller's tick so a `prism_tree_request_quit` flag set from a callback (a menu
        // command, a button's action — anything that runs on this same window-procedure thread) is
        // noticed on the NEXT sync tick and closes the window, exactly like the terminal arm's
        // top-of-loop flag check (c-abi.md §10a). The wrapper struct lives on THIS stack frame, which
        // outlives the whole `pumpUntilClosed` call.
        const Wrap = struct {
            win: *win32.Window,
            user_tick: ?*const fn (?*anyopaque, prism.Tick) void,
            user_ctx: ?*anyopaque,
            quit: *const bool,
            fn tick(ctx: ?*anyopaque, tk: prism.Tick) void {
                const self: *@This() = @ptrCast(@alignCast(ctx.?));
                if (self.user_tick) |t| t(self.user_ctx, tk);
                if (self.quit.*) self.win.close();
            }
        };
        var wrap = Wrap{ .win = &w, .user_tick = opts.on_tick, .user_ctx = opts.tick_ctx, .quit = qr };
        w.on_tick = Wrap.tick;
        w.tick_ctx = &wrap;
        w.startSync();
        w.pumpUntilClosed();
    } else {
        w.on_tick = opts.on_tick;
        w.tick_ctx = opts.tick_ctx;
        w.startSync();
        w.pumpUntilClosed();
    }
    w.deinit();
}

/// A native-window failure as a `RunError`: out of memory stays, the rest is `NativeWindowFailed`.
fn nativeError(e: anyerror) RunError {
    return if (e == error.OutOfMemory) error.OutOfMemory else error.NativeWindowFailed;
}

/// `semantic` mode: render the cap-gated agent projection of the tree to stderr (`std.debug.print`). The agent face is the
/// same tree, read by verb under a cap-set — no scraping. Rides alongside any render mode in a real app
/// (over a channel); offered standalone here for a headless agent harness.
fn runSemantic(root: *prism.Control, opts: Options) RunError!void {
    var sink = prism.SemanticText{};
    // A standalone headless run has no window manager — it IS the focus owner (focus-model.md
    // "A tree with no window is host_focused = true"). The same layer the render modes composite floats
    // above the root here too — the semantic face is projection-invariant (rendering-projections.md §3a).
    prism.semanticView(root, .{ .caps = opts.caps, .host_focused = true, .overlay = opts.overlay }, &sink);
    var out: [prism.SemanticText.REPORT_CAP]u8 = undefined;
    std.debug.print("{s}", .{sink.report(&out)});
}

// ── tests (host) — the dispatcher's render-to-buffer half + the mode parse ──────────────────────────
const testing = std.testing;

const TestHolder = struct {
    text: prism.TextBlock,
    border: prism.Border,
};

fn buildSmallTree(alloc: std.mem.Allocator) anyerror!*prism.Control {
    // A tiny tree the test owns: a bordered text block. Heap-allocated so it outlives the builder frame
    // (mirrors how a real `buildTree` allocates + wires a View struct).
    const h = try alloc.create(TestHolder);
    h.text = prism.TextBlock.init("hi");
    h.border = prism.Border.init(&h.text.control);
    return &h.border.control;
}

fn destroySmallTree(alloc: std.mem.Allocator, root: *prism.Control) void {
    const border: *prism.Border = @fieldParentPtr("control", root);
    const holder: *TestHolder = @fieldParentPtr("border", border);
    alloc.destroy(holder);
}

test "Mode.parse: maps the flag strings and rejects junk" {
    try testing.expectEqual(Mode.terminal, Mode.parse("terminal").?);
    try testing.expectEqual(Mode.window, Mode.parse("window").?);
    try testing.expectEqual(Mode.native, Mode.parse("native").?);
    try testing.expectEqual(Mode.semantic, Mode.parse("semantic").?);
    try testing.expect(Mode.parse("nope") == null);
}

test "Options.window_sink: null by default; a named sink renders to a buffer and never opens a window (desktop-host.md item 2)" {
    try testing.expect((Options{}).window_sink == null);
    const root = try buildSmallTree(testing.allocator);
    defer destroySmallTree(testing.allocator, root);
    // A named sink in any build, including `-Ddesktop=wgz`, is the render-to-buffer path: it returns, with no window.
    try runRoot(testing.allocator, root, .{ .mode = .window, .window_sink = .summary, .width = 10, .height = 3 });
    try runRoot(testing.allocator, root, .{ .mode = .window, .window_sink = .pixel, .width = 10, .height = 3 });
}

test "Options.window_sink null: .summary without a desktop host, a defined error on a target with no window (desktop-host.md item 2)" {
    if (comptime builtin.target.os.tag == .freestanding or builtin.target.cpu.arch.isWasm()) return error.SkipZigTest;
    const root = try buildSmallTree(testing.allocator);
    defer destroySmallTree(testing.allocator, root);
    if (comptime !has_desktop_window) {
        try testing.expect(!has_desktop_window);
        try runRoot(testing.allocator, root, .{ .mode = .window, .width = 10, .height = 3 });
    } else if (comptime !desktop_shell.supported) {
        // `-Ddesktop=wgz` on a target wgz has no window for: asked for, refused, not a crash.
        try testing.expectError(error.NoWindowSystem, runRoot(testing.allocator, root, .{ .mode = .window, .width = 10, .height = 3 }));
    } // else a real window opens: driven by scripts/desktop-drive.sh (Windows) and desktop-verify-x11 (Linux), and the C ABI's NoWindowSystem answer by cabi_test.zig
}

test "renderToFramebuffer: cell render rasterizes into a non-blank pixel buffer" {
    const root = try buildSmallTree(testing.allocator);
    defer destroySmallTree(testing.allocator, root);
    var rf = try renderToFramebuffer(testing.allocator, root, 10, 3, &prism.theme.system);
    defer rf.deinit(testing.allocator);
    // 10×3 cells × 8×8 font = 80×24 px.
    try testing.expectEqual(@as(u32, 80), rf.width);
    try testing.expectEqual(@as(u32, 24), rf.height);
    try testing.expectEqual(@as(usize, 80 * 24), rf.pixels.len);
    // The border draws box-drawing glyphs ⇒ at least one foreground pixel differs from the bg corner.
    const bg = prism.pixel_surface.pixelThemeFromSys(&prism.theme.system, &prism.theme.classic_system_colors).bg; // the host's field, as a PixelSession paints it
    try testing.expectEqual(prism.theme.classic_system_colors.bg, bg);
    var any_fg = false;
    for (rf.pixels) |p| {
        if (p != bg) {
            any_fg = true;
            break;
        }
    }
    try testing.expect(any_fg);
}

test "renderToFramebuffer / renderToPixelSurface: a pixel count past u32 is error.Overflow, before anything is allocated (8192x8192 from the C ABI)" {
    const root = try buildSmallTree(testing.allocator);
    defer destroySmallTree(testing.allocator, root);
    // testing.allocator would report a leak if either call allocated before failing.
    try testing.expectError(error.Overflow, renderToFramebuffer(testing.allocator, root, 8192, 8192, &prism.theme.system));
    try testing.expectError(error.Overflow, renderToPixelSurface(testing.allocator, root, 8192, 8192, &prism.theme.system));
    try testing.expectEqual(@as(usize, 65536 * 32767), try pixelCount(65536, 32767)); // the largest square-ish count that fits
}

test "renderToPixelSurface: cell render rasterizes into a truecolor pixel buffer (M1-A)" {
    const root = try buildSmallTree(testing.allocator);
    defer destroySmallTree(testing.allocator, root);
    const restore = prism.glyphs.force(.unicode);
    defer restore.restore();
    var ps = try renderToPixelSurface(testing.allocator, root, 10, 3, &prism.theme.default);
    defer ps.deinit(testing.allocator);
    // 10×3 cells × 8×8 font = 80×24 px (same extent as the framebuffer path).
    try testing.expectEqual(@as(u32, 80), ps.width);
    try testing.expectEqual(@as(u32, 24), ps.height);
    try testing.expectEqual(@as(usize, 80 * 24), ps.pixels.len);
    // The bordered tree draws box-drawing glyphs resolved through the truecolor PixelTheme ⇒ at least
    // one pixel is the theme's border green (0x00AA00), distinct from the black bg the buffer zeroed to.
    const border_green = prism.pixel_surface.default_pixel_theme.border;
    var any_border = false;
    for (ps.pixels) |p| {
        if (p == border_green) {
            any_border = true;
            break;
        }
    }
    try testing.expect(any_border);
}

test "renderToPixelSurface: PixelSession's cell look is byte-identical to it for the same tree" {
    const restore = prism.glyphs.force(.unicode);
    defer restore.restore();
    const psx = prism.pixel_surface;
    // Each theme through BOTH paths: the system theme (what a null `opts.theme` is) and a fixed one. The session derives its
    // pixel theme from the cell theme itself (no `ptheme`), the very derivation the sink uses.
    var first: ?[]u32 = null;
    defer if (first) |f| testing.allocator.free(f);
    for ([_]*const prism.Theme{ &prism.theme.system, &prism.theme.default }) |th| {
        const a = try buildSmallTree(testing.allocator);
        defer destroySmallTree(testing.allocator, a);
        const b = try buildSmallTree(testing.allocator);
        defer destroySmallTree(testing.allocator, b);
        var want = try renderToPixelSurface(testing.allocator, a, 10, 3, th);
        defer want.deinit(testing.allocator);
        const sess = try prism.PixelSession.init(testing.allocator, b, .{
            .theme = th.*, // a cell theme: the policy resolves the cell look
            .metrics = psx.font8x8_metrics,
        });
        defer sess.deinit();
        try sess.resize(80, 24, 0);
        try testing.expectEqual(prism.PixelSession.FrameResult.painted, sess.frame(prism.Instant.fromMicros(0)));
        try testing.expectEqualSlices(u32, want.pixels, sess.pixels());
        if (first) |f| {
            // the comparison is not vacuous: the system field is the host's, the fixed theme's is black
            try testing.expect(!std.mem.eql(u32, f, want.pixels));
        } else first = try testing.allocator.dupe(u32, want.pixels);
    }
}

test "semantic mode projects the tree under a cap-set (smoke)" {
    const root = try buildSmallTree(testing.allocator);
    defer destroySmallTree(testing.allocator, root);
    var sink = prism.SemanticText{};
    prism.semanticView(root, .{ .host_focused = true, .overlay = null }, &sink);
    try testing.expect(sink.slice().len > 0);
}

// ── freestanding `.terminal` arm (host-tested) — RISK-5 ─────────────────────────────────────────────
// `runEnixTerminal`/`enixRouteKey` are gated to freestanding only by `runApp`'s comptime dispatch, not
// by their own bodies (see the `runApp` doc comment) — both reference only `prism.enix_term`/
// `FocusRing`/`Surface`, all platform-free, so they're directly callable from a host test without
// restructuring the freestanding split. That split's shape (the hosted half as the explicit `else` arm)
// is unaffected: these tests call the private fns directly, they don't touch `runApp`'s dispatch at all.

var route_key_hits: u32 = 0;
// Consumes every key EXCEPT Escape. A REAL DEFECT this fixture had before RISK-2 landed: it used to
// consume unconditionally (`return true;`), which — once RISK-2 made `enixRouteKey` offer Escape to
// the focused control FIRST — silently swallowed Escape too, so a script whose only quit signal was a
// trailing lone Escape never actually quit (it kept looping, which is exactly how the outer loop's
// `orelse continue` hang, 01M0TM9H8, was reachable at all: the fixture's own bug HID a real bug behind
// a false "Escape still quits" assumption, in both the `runEnixTerminal` fake-Io tests AND this table's
// own first assertion below, which asserted the OLD `!enixRouteKey(...)` behavior while actually
// exercising the NEW consume-everything path — an assertion that could only have been passing against
// a stale build; it was never re-run after RISK-2 landed, per 01M0TM9H8's "gate could not complete"
// note). Declining Escape here models an ordinary control that doesn't special-case it (the popup-
// dismiss case that SHOULD consume Escape is pinned separately, in the dedicated RISK-2 test below).
/// The routing rule the shared pump applies to a decoded key, for the table tests below (a chord with a modifier is also
/// offered as a `KeyEdge` first). True = the loop keeps running.
fn enixRouteKey(edges: *prism.KeyEdges, hook: ?prism.HostEdgeHook, ring: *prism.FocusRing, ks: prism.Keystroke, raw_arrows: bool, overlay: ?*prism.OverlayLayer) bool {
    if (ks == .chord and !ks.chord.mods.isNone() and edges.tap(overlay, hook, ring, ks.chord.key, ks.chord.mods)) return true;
    return prism.routeLoopKey(overlay, null, ring, ks, raw_arrows) != .quit;
}

fn routeKeyHandler(_: *prism.Control, ks: prism.Keystroke) bool {
    route_key_hits += 1;
    return !(ks == .chord and ks.chord.key == .escape);
}

// Counts every key and declines all of them: a control with no use for an arrow (nothing moves on it).
fn declineKeyHandler(_: *prism.Control, _: prism.Keystroke) bool {
    route_key_hits += 1;
    return false;
}

test "enixRouteKey: table — Escape-only quit (Ks.char('q') is an ordinary printable now), an arrow is offered to the focused control and never moves focus, raw_arrows skips the caret/radio rules, tab/printables always reach FocusRing, k>=0x100 unmodeled reaches the focused control" {
    const Ks = prism.Keystroke;
    var edges: prism.KeyEdges = .{};
    var a = prism.TextBlock.init("a");
    var b = prism.TextBlock.init("b");
    a.control.on_keystroke = routeKeyHandler;
    b.control.on_keystroke = routeKeyHandler;
    const items = [_]*prism.Control{ &a.control, &b.control };
    var ring = prism.FocusRing.init(&items);
    try testing.expect(a.control.focused);

    // Escape quits (returns false); raw_arrows is irrelevant to it.
    try testing.expect(!enixRouteKey(&edges, null, &ring, Ks.key(.escape), false, null));
    try testing.expect(a.control.focused);

    // Ks.char('q') is no longer special (01M0TMZ71: prismsh-TUI needs it typeable) — it's an ordinary printable
    // that reaches the focused control's on_keystroke via FocusRing.handleKey, same as any other letter.
    route_key_hits = 0;
    try testing.expect(enixRouteKey(&edges, null, &ring, Ks.char('q'), false, null));
    try testing.expectEqual(@as(u32, 1), route_key_hits);
    try testing.expect(a.control.focused); // Ks.char('q') doesn't move focus

    // raw_arrows = false (default): the arrow is OFFERED to the focused control, and a handler that
    // consumes it keeps it -- all four reach on_keystroke and nothing moves.
    route_key_hits = 0;
    try testing.expect(enixRouteKey(&edges, null, &ring, Ks.key(.arrow_up), false, null));
    try testing.expect(enixRouteKey(&edges, null, &ring, Ks.key(.arrow_left), false, null));
    try testing.expect(enixRouteKey(&edges, null, &ring, Ks.key(.arrow_down), false, null));
    try testing.expect(enixRouteKey(&edges, null, &ring, Ks.key(.arrow_right), false, null));
    try testing.expectEqual(@as(u32, 4), route_key_hits);
    try testing.expect(a.control.focused);

    // ...and a control that DECLINES the arrow leaves focus where it is, in every direction.
    var c = prism.TextBlock.init("c");
    var d = prism.TextBlock.init("d");
    c.control.on_keystroke = declineKeyHandler;
    d.control.on_keystroke = declineKeyHandler;
    const decl_items = [_]*prism.Control{ &c.control, &d.control };
    var decl_ring = prism.FocusRing.init(&decl_items);
    route_key_hits = 0;
    try testing.expect(enixRouteKey(&edges, null, &decl_ring, Ks.key(.arrow_up), false, null));
    try testing.expect(enixRouteKey(&edges, null, &decl_ring, Ks.key(.arrow_left), false, null));
    try testing.expect(enixRouteKey(&edges, null, &decl_ring, Ks.key(.arrow_down), false, null));
    try testing.expect(enixRouteKey(&edges, null, &decl_ring, Ks.key(.arrow_right), false, null));
    try testing.expect(c.control.focused and !d.control.focused);
    try testing.expectEqual(@as(u32, 4), route_key_hits); // offered every time, declined every time

    // raw_arrows = true on the declining ring: the offer is made, the decline moves nothing.
    route_key_hits = 0;
    try testing.expect(enixRouteKey(&edges, null, &decl_ring, Ks.key(.arrow_up), true, null));
    try testing.expect(enixRouteKey(&edges, null, &decl_ring, Ks.key(.arrow_down), true, null));
    try testing.expect(c.control.focused);
    try testing.expect(!d.control.focused);
    try testing.expectEqual(@as(u32, 2), route_key_hits);

    // raw_arrows = true (prismsh-TUI's Repl history recall): arrows route to the focused control's
    // on_keystroke alone — focus does NOT move.
    route_key_hits = 0;
    try testing.expect(enixRouteKey(&edges, null, &ring, Ks.key(.arrow_up), true, null));
    try testing.expect(a.control.focused); // unchanged — no focus move under raw_arrows
    try testing.expectEqual(@as(u32, 1), route_key_hits);

    // Tab still cycles focus explicitly regardless of raw_arrows (it's outside the arrow match arm).
    try testing.expect(enixRouteKey(&edges, null, &ring, Ks.key(.tab), true, null));
    try testing.expect(b.control.focused);

    // A plain printable < 0x100 reaches the focused control's on_keystroke via FocusRing.handleKey.
    route_key_hits = 0;
    try testing.expect(enixRouteKey(&edges, null, &ring, Ks.char('x'), false, null));
    try testing.expectEqual(@as(u32, 1), route_key_hits);

    // k >= 0x100 that isn't a modeled arrow/esc goes to the focused control like any key (no router
    // filters by code point): no focus move, one handler hit.
    route_key_hits = 0;
    const idx_before = ring.idx;
    try testing.expect(enixRouteKey(&edges, null, &ring, Ks.char(0xF100), false, null));
    try testing.expectEqual(idx_before, ring.idx);
    try testing.expectEqual(@as(u32, 1), route_key_hits);
}

/// The fixtures' clock: constant, so a test that does not care about time sees none pass.
fn zeroNow(_: ?*anyopaque) prism.Instant {
    return prism.Instant.fromMicros(0);
}

/// A scripted, non-blocking `prism.enix_term.Io`: `readByte` walks `script` one byte at a time and,
/// once exhausted, reports `.quit` — NOT `.idle` forever (01M0TM9H8, the 2026-08-25 hang). A scripted
/// test whose bytes run out has nothing more to say, EVER, exactly like a closed pipe reporting EOF —
/// the old `?u8`-based fixture returned `null` (indistinguishable from "momentarily idle, try again"),
/// so a script whose trailing Escape got CONSUMED by a control (RISK-2, rather than quitting the loop)
/// left the OUTER loop's `orelse continue` spinning forever with no yield: three `zig build test`
/// attempts sat a test binary at 100% CPU for 45-50 minutes each before anyone read `ps` instead of
/// assuming shared-cache lock contention. `write` captures every emitted byte so a test can inspect the
/// present-diff sink. Same fixture shape as `enix_term.zig`'s own host-test `Cap`, extended with `.quit`.
///
/// `.idle` (as opposed to `.quit`) is NOT modeled here — a fixed byte-script can't express "idle for a
/// while, then something else happens" without extra state, and no existing test needs that; see
/// `ScriptedIo` / `AlwaysIdleIo` below for the tests that specifically need `.idle`.
///
/// NIT-1: `write_calls` counts `write` INVOCATIONS (not bytes) — `presentDiff` calls `io.write`
/// unconditionally every time it RUNS (once for the delta, plus once more for the force-full clear on
/// the very first present), so this is the proof a real present actually ran, independent of the
/// `on_tick` hook below (which fires BEFORE the dirty-gated present each outer iteration and so would
/// keep counting iterations even if the present itself were skipped).
const FakeIo = struct {
    script: []const u8,
    idx: usize = 0,
    write_buf: [512]u8 = undefined,
    write_len: usize = 0,
    write_calls: u32 = 0,

    fn readByte(ctx: ?*anyopaque) prism.enix_term.ReadOutcome {
        const self: *FakeIo = @ptrCast(@alignCast(ctx.?));
        if (self.idx >= self.script.len) return .quit;
        const b = self.script[self.idx];
        self.idx += 1;
        return .{ .byte = b };
    }
    fn write(ctx: ?*anyopaque, bytes: []const u8) void {
        const self: *FakeIo = @ptrCast(@alignCast(ctx.?));
        self.write_calls += 1;
        for (bytes) |b| {
            if (self.write_len < self.write_buf.len) self.write_buf[self.write_len] = b;
            self.write_len += 1;
        }
    }
    fn sink(self: *const FakeIo) []const u8 {
        return self.write_buf[0..self.write_len];
    }
};

/// A minimal Io that reports EXACTLY the outcomes in `plan`, in order, then `@panic`s if asked for more
/// (a test that over-reads its own script has a bug worth catching loud, not a fixture that silently
/// masks it by falling back to some default). Used where a test needs `.idle` specifically —
/// distinguishing "genuinely idle right now, try again" from `.quit` (EOF) — which the always-exhausts-
/// to-`.quit` `FakeIo` above cannot express.
const ScriptedIo = struct {
    plan: []const prism.enix_term.ReadOutcome,
    idx: usize = 0,
    write_calls: u32 = 0,

    fn readByte(ctx: ?*anyopaque) prism.enix_term.ReadOutcome {
        const self: *ScriptedIo = @ptrCast(@alignCast(ctx.?));
        if (self.idx >= self.plan.len) @panic("ScriptedIo: read past the end of its own plan");
        const o = self.plan[self.idx];
        self.idx += 1;
        return o;
    }
    fn write(ctx: ?*anyopaque, _: []const u8) void {
        const self: *ScriptedIo = @ptrCast(@alignCast(ctx.?));
        self.write_calls += 1;
    }
};

/// An Io that reports `.idle` unconditionally, forever — the fixture for 01M0TM9H8's per-test guard
/// (`runEnixTerminalImpl`'s `max_idle_reads` parameter): a well-formed test never wants to lean on the bound to terminate a REAL
/// scenario (that's what `.quit` is for), but the guard itself needs an Io that WOULD spin forever
/// without it, to prove the bound is what stops it.
const AlwaysIdleIo = struct {
    fn readByte(_: ?*anyopaque) prism.enix_term.ReadOutcome {
        return .idle;
    }
    fn write(_: ?*anyopaque, _: []const u8) void {}
};

// NIT-1: renamed from `present_count`/`countPresent` — this counts LOOP ITERATIONS (the `on_tick` hook
// fires once per outer iteration, BEFORE `et.present` runs), not presents. `FakeIo.write_calls` above is
// the thing that actually proves a present happened; the two together pin both "how many times did the
// loop turn" and "did each turn really present".
var iter_count: u32 = 0;
fn countIter(_: ?*anyopaque, _: prism.Tick) void {
    iter_count += 1;
}

test "runEnixTerminal (fake Io, raw_arrows=false): a plain key + a byte-by-byte arrow escape reach a consuming handler, one present per outer iteration, a trailing lone Escape quits" {
    var a = prism.TextBlock.init("a");
    var b = prism.TextBlock.init("b");
    a.control.on_keystroke = routeKeyHandler;
    b.control.on_keystroke = routeKeyHandler;
    var kids = [_]*prism.Control{ &a.control, &b.control };
    var panel = prism.StackPanel.init(&kids);
    const root = &panel.control;

    const w: u16 = 10;
    const h: u16 = 3;
    var front = try prism.Surface.init(testing.allocator, w, h);
    defer front.deinit(testing.allocator);
    var back = try prism.Surface.init(testing.allocator, w, h);
    defer back.deinit(testing.allocator);

    // 'a' (a plain key, routed to on_keystroke) — then an Up-arrow escape sequence delivered ONE BYTE PER
    // readByte call (ESC, '[', 'A' — exercising the mid-escape read-ahead loop) — then a lone ESC with
    // nothing after it: the script is now EXHAUSTED, so the inner loop's next `readByte` reports
    // `.quit` (FakeIo's contract, 01M0TM9H8) and `runEnixTerminal` returns UNCONDITIONALLY right there
    // — it never even reaches `Decoder.flush()`/`enixRouteKey` for this trailing ESC (that path is
    // pinned separately below, "ScriptedIo... resolves via Decoder.flush").
    var io_state = FakeIo{ .script = &.{ 'a', 0x1b, '[', 'A', 0x1b } };
    var force_full: bool = true;
    iter_count = 0;
    route_key_hits = 0;

    try runEnixTerminal(root, .{
        .width = w,
        .height = h,
        .focus_items = &kids,
        .on_tick = countIter,
        .enix_terminal = .{
            .io = .{ .ctx = &io_state, .write = FakeIo.write, .readByte = FakeIo.readByte, .now = zeroNow },
            .front = &front,
            .back = &back,
            .force_full = &force_full,
        },
    });

    // Exactly 3 outer-loop iterations reach `present` (on_tick fires once per iteration, right before
    // it): 'a' (iter 1), the whole ESC/[/A read-ahead resolves inside iter 2's inner loop without
    // `present` running again, the lone trailing ESC's continuation read reports `.quit` inside iter
    // 3's inner loop and returns before a 4th present.
    try testing.expectEqual(@as(u32, 3), iter_count);
    // RISK-1 gates `presentDiff` on the `Scheduler`'s dirty check (or `force_full`): iter 1 presents
    // (2 writes: force_full's clear + the delta); `routeKeyHandler` consumes both 'a' and the Up arrow
    // without invalidating, so iters 2 and 3 are idle and skipped. Total: 2.
    try testing.expectEqual(@as(u32, 2), io_state.write_calls);
    // The Up arrow was OFFERED to the focused control and its handler consumed it: both keys reached
    // on_keystroke and focus stayed on `a` (a decline moves nothing either: the next test).
    try testing.expect(a.control.focused);
    try testing.expect(!b.control.focused);
    try testing.expectEqual(@as(u32, 2), route_key_hits);
    // The sink saw the first present's full-screen clear (force_full on frame 1).
    try testing.expect(std.mem.find(u8, io_state.sink(), "\x1b[2J") != null);
    try testing.expect(io_state.write_len > 0);
}

test "runEnixTerminal (fake Io, raw_arrows=false): an arrow escape on a control that DECLINES it moves nothing" {
    var a = prism.TextBlock.init("a");
    var b = prism.TextBlock.init("b");
    a.control.on_keystroke = declineKeyHandler;
    b.control.on_keystroke = declineKeyHandler;
    var kids = [_]*prism.Control{ &a.control, &b.control };
    var panel = prism.StackPanel.init(&kids);
    const root = &panel.control;

    const w: u16 = 10;
    const h: u16 = 3;
    var front = try prism.Surface.init(testing.allocator, w, h);
    defer front.deinit(testing.allocator);
    var back = try prism.Surface.init(testing.allocator, w, h);
    defer back.deinit(testing.allocator);

    // 'a' (a plain key, routed to on_keystroke) — then an Up-arrow escape sequence delivered ONE BYTE PER
    // readByte call (ESC, '[', 'A' — exercising the mid-escape read-ahead loop) — then a lone ESC with
    // nothing after it: the script is now EXHAUSTED, so the inner loop's next `readByte` reports
    // `.quit` (FakeIo's contract, 01M0TM9H8) and `runEnixTerminal` returns UNCONDITIONALLY right there
    // — it never even reaches `Decoder.flush()`/`enixRouteKey` for this trailing ESC (that path is
    // pinned separately below, "ScriptedIo... resolves via Decoder.flush").
    var io_state = FakeIo{ .script = &.{ 'a', 0x1b, '[', 'A', 0x1b } };
    var force_full: bool = true;
    iter_count = 0;
    route_key_hits = 0;

    try runEnixTerminal(root, .{
        .width = w,
        .height = h,
        .focus_items = &kids,
        .on_tick = countIter,
        .enix_terminal = .{
            .io = .{ .ctx = &io_state, .write = FakeIo.write, .readByte = FakeIo.readByte, .now = zeroNow },
            .front = &front,
            .back = &back,
            .force_full = &force_full,
        },
    });

    try testing.expectEqual(@as(u32, 3), iter_count);
    // iter 1 presents (2 writes); 'a' and the declined Up invalidate nothing, so no later present. Total: 2.
    try testing.expectEqual(@as(u32, 2), io_state.write_calls);
    // Up was offered to `a`'s handler and declined: focus stays on a.
    try testing.expect(a.control.focused);
    try testing.expect(!b.control.focused);
    try testing.expectEqual(@as(u32, 2), route_key_hits); // 'a' and the declined Up were both offered
    // The sink saw the first present's full-screen clear (force_full on frame 1).
    try testing.expect(std.mem.find(u8, io_state.sink(), "\x1b[2J") != null);
    try testing.expect(io_state.write_len > 0);
}

test "runEnixTerminal (fake Io, raw_arrows=true): the same arrow byte sequence routes to on_keystroke instead of moving focus" {
    var a = prism.TextBlock.init("a");
    var b = prism.TextBlock.init("b");
    a.control.on_keystroke = routeKeyHandler;
    b.control.on_keystroke = routeKeyHandler;
    var kids = [_]*prism.Control{ &a.control, &b.control };
    var panel = prism.StackPanel.init(&kids);
    const root = &panel.control;

    const w: u16 = 10;
    const h: u16 = 3;
    var front = try prism.Surface.init(testing.allocator, w, h);
    defer front.deinit(testing.allocator);
    var back = try prism.Surface.init(testing.allocator, w, h);
    defer back.deinit(testing.allocator);

    // Identical script to the raw_arrows=false test above ('a', then Up delivered byte-by-byte, then a
    // trailing lone ESC) — only `raw_arrows` differs, isolating that one variable.
    var io_state = FakeIo{ .script = &.{ 'a', 0x1b, '[', 'A', 0x1b } };
    var force_full: bool = true;
    iter_count = 0;
    route_key_hits = 0;

    try runEnixTerminal(root, .{
        .width = w,
        .height = h,
        .focus_items = &kids,
        .on_tick = countIter,
        .raw_arrows = true,
        .enix_terminal = .{
            .io = .{ .ctx = &io_state, .write = FakeIo.write, .readByte = FakeIo.readByte, .now = zeroNow },
            .front = &front,
            .back = &back,
            .force_full = &force_full,
        },
    });

    try testing.expectEqual(@as(u32, 3), iter_count);
    // RISK-1: unlike the raw_arrows=false test, NEITHER key here ever invalidates the tree —
    // `routeKeyHandler` (both 'a' and, under raw_arrows=true, the Up arrow too) is a bare counter bump,
    // and `raw_arrows=true` means the arrow never reaches `ring.move` (the only thing that WOULD
    // invalidate). So only iter 1's initial-dirty frame ever presents; iters 2 and 3 are genuinely idle
    // and the dirty-gate skips them — this is the exact CPU saving RISK-1 exists for.
    try testing.expectEqual(@as(u32, 2), io_state.write_calls);
    // raw_arrows=true: the Up arrow did NOT move focus — it routed to the focused control's on_keystroke,
    // same as 'a' did. Focus is still on `a` (FocusRing's initial focus) for both hits.
    try testing.expect(a.control.focused);
    try testing.expect(!b.control.focused);
    try testing.expectEqual(@as(u32, 2), route_key_hits); // 'a' AND the Up arrow both reached on_keystroke
}

test "runEnixTerminal (fake Io): a lone Escape at an exhausted script quits via .quit (EOF), not Decoder.flush" {
    var a = prism.TextBlock.init("a");
    var b = prism.TextBlock.init("b");
    var kids = [_]*prism.Control{ &a.control, &b.control };
    var panel = prism.StackPanel.init(&kids);
    const root = &panel.control;

    const w: u16 = 10;
    const h: u16 = 3;
    var front = try prism.Surface.init(testing.allocator, w, h);
    defer front.deinit(testing.allocator);
    var back = try prism.Surface.init(testing.allocator, w, h);
    defer back.deinit(testing.allocator);

    // ESC with nothing after it: the script is now EXHAUSTED, so the inner read-ahead loop's next
    // `readByte` reports `.quit` (FakeIo's EOF contract, 01M0TM9H8) and `runEnixTerminal` returns
    // UNCONDITIONALLY right there — it never reaches `Decoder.flush()`. See the SEPARATE test right
    // below ("... resolves via Decoder.flush, distinct from a .quit EOF") for the genuinely-idle path,
    // which needs `ScriptedIo` (a fixed byte-script can't express "idle, then nothing" distinctly from
    // "exhausted" — that's exactly the ambiguity 01M0TM9H8's `.quit` outcome was added to resolve).
    var io_state = FakeIo{ .script = &.{0x1b} };
    var force_full: bool = true;
    iter_count = 0;

    try runEnixTerminal(root, .{
        .width = w,
        .height = h,
        .focus_items = &kids,
        .on_tick = countIter,
        .enix_terminal = .{
            .io = .{ .ctx = &io_state, .write = FakeIo.write, .readByte = FakeIo.readByte, .now = zeroNow },
            .front = &front,
            .back = &back,
            .force_full = &force_full,
        },
    });

    // Returns after exactly one present (the loop never gets a second iteration); focus untouched.
    try testing.expectEqual(@as(u32, 1), iter_count);
    try testing.expectEqual(@as(u32, 2), io_state.write_calls); // NIT-1: force_full's clear + the delta
    try testing.expect(a.control.focused);
    try testing.expect(std.mem.find(u8, io_state.sink(), "\x1b[2J") != null);
}

test "runEnixTerminal (ScriptedIo): a lone Escape resolves via Decoder.flush on a genuine .idle, distinct from a .quit EOF" {
    // The twin of the test above, but with the INPUT SOURCE genuinely idle (not exhausted) after the
    // ESC — exercising `Decoder.flush()` specifically, which the `.quit`-on-exhaustion `FakeIo` fixture
    // can no longer reach for a trailing lone Escape (01M0TM9H8 made the two outcomes distinct on
    // purpose: `.idle` = "nothing right now, ask again", `.quit` = "EOF/hard stop, never ask again" —
    // production `.idle` is exactly what a `u.readDeadline` timeout reports, e.g. `prismsh.zig`'s
    // `tuiReadByteIo`).
    var a = prism.TextBlock.init("a");
    var b = prism.TextBlock.init("b");
    var kids = [_]*prism.Control{ &a.control, &b.control };
    var panel = prism.StackPanel.init(&kids);
    const root = &panel.control;

    const w: u16 = 10;
    const h: u16 = 3;
    var front = try prism.Surface.init(testing.allocator, w, h);
    defer front.deinit(testing.allocator);
    var back = try prism.Surface.init(testing.allocator, w, h);
    defer back.deinit(testing.allocator);

    // ESC, then ONE genuinely-idle read: the inner read-ahead loop's next `readByte` reports `.idle`
    // (not `.quit`), so `Decoder.flush()` resolves the dangling ESC to Escape — a DIFFERENT path than a
    // CSI final byte — and `enixRouteKey` quits on it. `ScriptedIo` panics if asked for a THIRD read,
    // pinning that the function returns right here and never loops back for more input.
    var io_state = ScriptedIo{ .plan = &.{ .{ .byte = 0x1b }, .idle } };
    var force_full: bool = true;
    iter_count = 0;

    try runEnixTerminal(root, .{
        .width = w,
        .height = h,
        .focus_items = &kids,
        .on_tick = countIter,
        .enix_terminal = .{
            .io = .{ .ctx = &io_state, .write = ScriptedIo.write, .readByte = ScriptedIo.readByte, .now = zeroNow },
            .front = &front,
            .back = &back,
            .force_full = &force_full,
        },
    });

    // Same observable shape as the `.quit`-EOF test above (one present, focus untouched) — proving the
    // two distinct outcomes (`.idle`+flush vs. `.quit`) converge on the same correct result.
    try testing.expectEqual(@as(u32, 1), iter_count);
    try testing.expect(a.control.focused);
}

test "runEnixTerminal (RISK-1): an idle prompt does not re-present after the first frame, and a real change makes it present again" {
    // The dirty-gate's whole point, pinned directly: a control tree that never changes must NOT keep
    // paying for measure+arrange+render+diff on every outer-loop turn. `ScriptedIo` drives several
    // `.idle` outer-loop turns (each one on_tick-and-check-dirty, no key ever arrives), then a real key
    // that DOES invalidate something (Tab, moving focus), then more `.idle` turns, then `.quit`.
    var a = prism.TextBlock.init("a");
    var b = prism.TextBlock.init("b");
    var kids = [_]*prism.Control{ &a.control, &b.control };
    var panel = prism.StackPanel.init(&kids);
    const root = &panel.control;

    const w: u16 = 10;
    const h: u16 = 3;
    var front = try prism.Surface.init(testing.allocator, w, h);
    defer front.deinit(testing.allocator);
    var back = try prism.Surface.init(testing.allocator, w, h);
    defer back.deinit(testing.allocator);

    // idle, idle, idle (three genuinely-quiescent outer-loop turns) — then Tab (moves focus, dirties the
    // tree) — then idle, idle again — then quit.
    var io_state = ScriptedIo{ .plan = &.{
        .idle,             .idle, .idle,
        .{ .byte = '\t' }, .idle, .idle,
        .quit,
    } };
    var force_full: bool = true;
    iter_count = 0;

    try runEnixTerminal(root, .{
        .width = w,
        .height = h,
        .focus_items = &kids,
        .on_tick = countIter,
        .enix_terminal = .{
            .io = .{ .ctx = &io_state, .write = ScriptedIo.write, .readByte = ScriptedIo.readByte, .now = zeroNow },
            .front = &front,
            .back = &back,
            .force_full = &force_full,
        },
    });

    // 7 outer-loop turns total (3 idle + Tab + 2 idle, then the 7th read is the terminating .quit — the
    // loop body that turn never reaches a present, it returns from inside the readByte switch).
    try testing.expectEqual(@as(u32, 7), iter_count);
    // Only 2 of those 7 turns actually present: the FIRST (everything starts dirty) and the one
    // immediately after Tab moved focus (the only real change in the whole script). The 5 purely-idle
    // turns present ZERO times between them — this IS the CPU saving RISK-1 exists for; before this
    // fix every one of the 7 turns would have re-measured/re-arranged/re-rendered the tree regardless.
    try testing.expectEqual(@as(u32, 3), io_state.write_calls); // iter1: clear+delta (2) + post-Tab: delta (1)
    try testing.expect(b.control.focused);
    try testing.expect(!a.control.focused);
}

// Support for the next test only: an `on_tick` that mimics an OUTSIDE caller re-arming `force_full`
// (BUG-3's repaint seam — prismsh.zig's `evalAndDrain`) on a chosen outer-loop turn, with the control
// tree otherwise completely idle (no key ever arrives that turn, nothing else invalidates anything).
var reamr_ff_target: ?*bool = null;
var reamr_ff_on_iter: u32 = 0;
fn reamrForceFullOnTick(_: ?*anyopaque, _: prism.Tick) void {
    iter_count += 1;
    if (iter_count == reamr_ff_on_iter) {
        if (reamr_ff_target) |p| p.* = true;
    }
}

test "runEnixTerminal: a force_full re-arm on an otherwise-idle turn still repaints `back` before presentDiff reads it" {
    // `presentDiff`'s own doc (enix_term.zig) assumes `back` already holds a freshly rendered frame —
    // a contract only the dirty-gated `sched.frame` normally guarantees. A `force_full` re-arm with the
    // tree otherwise clean (BUG-3's repaint seam firing with nothing else invalidated that turn) used to
    // fall straight through to `presentDiff` with a STALE `back` (whatever the previous swap left in
    // it): clear the screen, blank `front`, diff blank-front against stale-back, swap — a blank repaint
    // instead of the real content. The fix (`gate.begin(area, force_full)`, run_app.zig) forces the gate dirty
    // FIRST whenever a full present is coming, so `back` is always freshly rendered before `presentDiff` reads it.
    var a = prism.TextBlock.init("a");
    var b = prism.TextBlock.init("b");
    var kids = [_]*prism.Control{ &a.control, &b.control };
    var panel = prism.StackPanel.init(&kids);
    const root = &panel.control;

    const w: u16 = 10;
    const h: u16 = 3;
    var front = try prism.Surface.init(testing.allocator, w, h);
    defer front.deinit(testing.allocator);
    var back = try prism.Surface.init(testing.allocator, w, h);
    defer back.deinit(testing.allocator);

    var force_full: bool = true; // caller-set initial value, per EnixTerminal.force_full's contract
    reamr_ff_target = &force_full;
    reamr_ff_on_iter = 3; // re-arm force_full on the 3rd outer-loop turn — nothing else invalidates it
    iter_count = 0;

    // idle, idle, idle (turn 3's on_tick fires BEFORE the gate check and re-arms force_full there),
    // quit. No `.byte` ever arrives, so nothing in the tree is ever invalidated by a key.
    var io_state = ScriptedIo{ .plan = &.{ .idle, .idle, .idle, .quit } };

    try runEnixTerminal(root, .{
        .width = w,
        .height = h,
        .focus_items = &kids,
        .on_tick = reamrForceFullOnTick,
        .enix_terminal = .{
            .io = .{ .ctx = &io_state, .write = ScriptedIo.write, .readByte = ScriptedIo.readByte, .now = zeroNow },
            .front = &front,
            .back = &back,
            .force_full = &force_full,
        },
    });

    // Turn 1: the tree starts genuinely dirty (fresh Controls default `needs_render = true`) AND
    // force_full is true from init — paints "a"/"b" into `back`, presents, swaps: `front` now holds the
    // rendered content, `back` holds the (blanked) old front. Turn 2: idle, nothing re-armed, nothing
    // dirty — no present; front/back unchanged. Turn 3: on_tick re-arms force_full with the tree STILL
    // otherwise clean — the regression case. Without the fix, `back` stays the stale-blank surface from
    // turn 1's swap and `presentDiff` still runs (force_full is true): clear + blank front, diff
    // blank-vs-blank (no real content survives anywhere), swap — `front` ends up BLANK. With the fix,
    // `sched.invalidateAll()` forces a real re-render of `back` first, so `front` ends up holding the
    // actual glyphs again after the swap.
    try testing.expectEqualStrings("a", front.at(0, 0).glyph());
    try testing.expectEqualStrings("b", front.at(0, 1).glyph());
}

test "runEnixTerminal: an Io that idles forever fails LOUD via error.EnixTerminalIdleExhausted instead of hanging" {
    // The regression this guards against: a test whose Io can go `.idle` without ever producing a
    // `.byte`/`.quit` (a bug in a future fixture, or a real loop regression) used to spin the outer
    // loop's `orelse continue` forever with zero pacing — a host CPU core pinned at 100% until the
    // harness's OWN timeout finally killed it, tens of minutes later, misread as cache contention
    // (2026-08-25). `runEnixTerminalImpl`'s bound converts that into an immediate, named test FAILURE.
    var a = prism.TextBlock.init("a");
    const root = &a.control;

    const w: u16 = 10;
    const h: u16 = 3;
    var front = try prism.Surface.init(testing.allocator, w, h);
    defer front.deinit(testing.allocator);
    var back = try prism.Surface.init(testing.allocator, w, h);
    defer back.deinit(testing.allocator);

    var force_full: bool = true;
    const result = runEnixTerminalImpl(root, .{
        .width = w,
        .height = h,
        .enix_terminal = .{
            .io = .{ .ctx = null, .write = AlwaysIdleIo.write, .readByte = AlwaysIdleIo.readByte, .now = zeroNow },
            .front = &front,
            .back = &back,
            .force_full = &force_full,
        },
    }, 8); // small: this test must be FAST, not merely bounded
    try testing.expectError(error.EnixTerminalIdleExhausted, result);
}

test "runEnixTerminal composites a pushed overlay over the base render, not just the headless seam" {
    // Before this fix, `run_app.Options` had no `overlay` field at all — a C ABI caller's
    // `prism_tree_overlay_push`'d popup rendered only through the headless `prism_tree_frame` polling
    // seam, never through `prism_tree_run`'s real terminal loop. This pins the FREESTANDING arm's
    // half of that fix (the hosted `.terminal` arm's `terminal.zig` needs a real TTY and has no host
    // test seam — see `cabi_test.zig`'s "the run loop itself needs a real TTY" note — so this is the
    // host-testable proof the SHARED mechanism, `Options.overlay`, actually composites).
    var base = prism.TextBlock.init("BASE");
    const root = &base.control;
    var ovr = prism.TextBlock.init("OVR");

    const w: u16 = 10;
    const h: u16 = 3;
    var front = try prism.Surface.init(testing.allocator, w, h);
    defer front.deinit(testing.allocator);
    var back = try prism.Surface.init(testing.allocator, w, h);
    defer back.deinit(testing.allocator);

    var layer = prism.OverlayLayer{};
    _ = try layer.push(&ovr.control, .{ .x = 0, .y = 1, .w = 4, .h = 1 }, null);

    // A lone Escape byte with nothing after it: the script is exhausted, so `pumpInput`'s continuation
    // read (the Escape-vs-sequence disambiguation) reports `.quit` and the loop ends right there — but not before the
    // FIRST frame (render + composite + present) already ran, top of loop, ahead of the read at all.
    var io_state = FakeIo{ .script = &.{0x1b} };
    var force_full: bool = true;

    try runEnixTerminal(root, .{
        .width = w,
        .height = h,
        .overlay = &layer,
        .enix_terminal = .{
            .io = .{ .ctx = &io_state, .write = FakeIo.write, .readByte = FakeIo.readByte, .now = zeroNow },
            .front = &front,
            .back = &back,
            .force_full = &force_full,
        },
    });

    // The base tree rendered at row 0...
    try testing.expectEqualStrings("B", front.at(0, 0).glyph());
    try testing.expectEqualStrings("A", front.at(1, 0).glyph());
    try testing.expectEqualStrings("S", front.at(2, 0).glyph());
    try testing.expectEqualStrings("E", front.at(3, 0).glyph());
    // ...and the overlay composited over it at row 1 (its pushed rect) — the actual regression: before
    // the fix this row stayed BLANK because `runEnixTerminal` never called `layer.render` at all.
    try testing.expectEqualStrings("O", front.at(0, 1).glyph());
    try testing.expectEqualStrings("V", front.at(1, 1).glyph());
    try testing.expectEqualStrings("R", front.at(2, 1).glyph());
}

test "runEnixTerminal: the topmost overlay's on_keystroke gets first crack at every key" {
    var base = prism.TextBlock.init("BASE");
    const root = &base.control;

    var hit_count: u32 = 0;
    const Overlay = struct {
        var hits: *u32 = undefined;
        fn onKey(_: *prism.Control, ks: prism.Keystroke) bool {
            hits.* += 1;
            return ks == .chord and ks.chord.key == .escape; // consume Escape only — the popup-dismiss shape (repl.zig:353)
        }
    };
    Overlay.hits = &hit_count;
    var ovr = prism.TextBlock.init("OVR");
    ovr.control.on_keystroke = Overlay.onKey;

    const w: u16 = 10;
    const h: u16 = 3;
    var front = try prism.Surface.init(testing.allocator, w, h);
    defer front.deinit(testing.allocator);
    var back = try prism.Surface.init(testing.allocator, w, h);
    defer back.deinit(testing.allocator);

    var layer = prism.OverlayLayer{};
    _ = try layer.push(&ovr.control, .{ .x = 0, .y = 1, .w = 4, .h = 1 }, null);

    var force_full: bool = true;
    // A lone Escape byte, then a genuine `.idle` (resolves it via `Decoder.flush()`, NOT the `.quit`/EOF
    // path a plain FakeIo would take) — this is what actually routes the key through `enixRouteKey`.
    var io_state = ScriptedIo{
        .plan = &.{
            .{ .byte = 0x1b },
            .idle,
            .quit, // the outer loop's next top-of-loop read ends the test
        },
    };

    try runEnixTerminal(root, .{
        .width = w,
        .height = h,
        .overlay = &layer,
        .enix_terminal = .{
            .io = .{ .ctx = &io_state, .write = ScriptedIo.write, .readByte = ScriptedIo.readByte, .now = zeroNow },
            .front = &front,
            .back = &back,
            .force_full = &force_full,
        },
    });

    // Without the fix, `enixRouteKey` never consults the overlay at all: Escape falls straight to the
    // (unfocused, empty) FocusRing, is never consumed, and the loop quits WITHOUT the overlay's on_keystroke
    // ever firing.
    try testing.expectEqual(@as(u32, 1), hit_count);
}

test "runEnixTerminal: Escape with a ContextMenu open CLOSES THE MENU and the app keeps running" {
    // The review's hazard: the menu wired no key handling and the loop let a key the top entry didn't
    // consume fall through to the ring, so an open menu was display-only and Escape QUIT THE APP. Now the
    // menu owns the keyboard while it floats (its generic on_keystroke), and the loop routes exclusively to it.
    var typed = prism.TextBlock.init("base");
    const Typed = struct {
        var got: ?prism.Keystroke = null;
        fn onKey(_: *prism.Control, k: prism.Keystroke) bool {
            got = k;
            return true;
        }
    };
    typed.control.on_keystroke = Typed.onKey;
    const focus = [_]*prism.Control{&typed.control};

    const items = [_]prism.ContextMenuItem{
        .{ .menu_item = .{ .label = "Cut" } },
        .{ .menu_item = .{ .label = "Copy" } },
    };
    var cm = prism.ContextMenu.init(&items);
    const w: u16 = 20;
    const h: u16 = 6;
    var layer = prism.OverlayLayer{};
    layer.bounds = .{ .w = w, .h = h };
    try cm.open(&layer, null, 1, 1);
    var front = try prism.Surface.init(testing.allocator, w, h);
    defer front.deinit(testing.allocator);
    var back = try prism.Surface.init(testing.allocator, w, h);
    defer back.deinit(testing.allocator);
    var force_full: bool = true;
    Typed.got = null;
    var io_state = ScriptedIo{
        .plan = &.{
            .{ .byte = 0x1b },
            .idle, // Decoder.flush resolves the lone Escape → routed while the menu is open
            .{ .byte = 'z' }, // the loop is still alive: this reaches the base tree's focused control
            .quit,
        },
    };
    try runEnixTerminal(&typed.control, .{
        .width = w,
        .height = h,
        .focus_items = &focus,
        .overlay = &layer,
        .enix_terminal = .{
            .io = .{ .ctx = &io_state, .write = ScriptedIo.write, .readByte = ScriptedIo.readByte, .now = zeroNow },
            .front = &front,
            .back = &back,
            .force_full = &force_full,
        },
    });
    try testing.expect(!layer.contains(&cm.control)); // Escape closed the menu…
    try testing.expectEqual(@as(?prism.Keystroke, prism.Keystroke.char('z')), Typed.got); // …and did not quit: the next key was read and routed
    try testing.expectEqual(@as(usize, 4), io_state.idx); // the whole plan ran — no early return on Escape
}

test "enixRouteKey: Escape is offered to the focused control FIRST — a control that consumes it (e.g. a popup dismiss) is NOT a quit (RISK-2)" {
    var edges: prism.KeyEdges = .{};
    var a = prism.TextBlock.init("a");
    const items = [_]*prism.Control{&a.control};
    var ring = prism.FocusRing.init(&items);

    // A control that claims Escape for itself (mirrors `prism.Repl.onKeystroke`'s popup-dismiss case,
    // repl.zig:353 — `0x1B => { self.closePopup(); return true; }`): consumed, the loop keeps going.
    a.control.on_keystroke = struct {
        fn h(_: *prism.Control, ks: prism.Keystroke) bool {
            return ks == .chord and ks.chord.key == .escape; // consume Escape only, same shape a popup-open Repl has
        }
    }.h;
    try testing.expect(enixRouteKey(&edges, null, &ring, prism.Keystroke.key(.escape), false, null)); // consumed ⇒ true ⇒ caller keeps looping

    // The SAME control declining Escape (the popup-closed / no-popup shape, repl.zig's own "Escape not
    // consumed (passes to FocusRing)" test) falls through to the quit path unchanged.
    a.control.on_keystroke = struct {
        fn h(_: *prism.Control, _: prism.Keystroke) bool {
            return false;
        }
    }.h;
    try testing.expect(!enixRouteKey(&edges, null, &ring, prism.Keystroke.key(.escape), false, null)); // not consumed ⇒ false ⇒ caller quits

    // No `on_keystroke` at all (the common case: most apps never wire one) — FocusRing.handleKey's own
    // `if (f.on_keystroke) |h| return h(f, ks); return false;` — still quits, matching every consumer
    // before this fix (prismtui, prismsh's Repl-without-a-popup).
    a.control.on_keystroke = null;
    try testing.expect(!enixRouteKey(&edges, null, &ring, prism.Keystroke.key(.escape), false, null));
}

test "Decoder: a lone Escape with NO flush() call stays PENDING forever — the decoder-level proof of why readByte's idle (null) signal is load-bearing (BUG-1)" {
    // BUG-1's actual regression lived in `prismsh.zig`'s `tuiReadByteIo` and `prismtui.zig`'s
    // `readByteIo`: both called a BLOCKING `u.read` (`== u.readDeadline(fd, buf, 0)`, `0` = block
    // forever), so `readByte` never reported "nothing available right now" — the ONLY signal
    // `runEnixTerminal`'s inner loop (this file) uses to call `Decoder.flush()`. Those two call sites
    // are freestanding Enix code (real syscalls, no host stub) and cannot be exercised from this host
    // suite — a `FakeIo` that "mimics a blocking reader" by simply never returning `null` from
    // `runEnixTerminal` would have to feed it SOMETHING on every call, and every modeled continuation
    // byte (a CSI opener, a digit, an unmodeled final) either resolves the escape a DIFFERENT way or
    // loops the decoder's OWN inner `while (true)` forever — there is no bounded, hang-free script that
    // reaches `runEnixTerminal`'s `orelse` (idle) arm without a genuine `null`. So this is the closest
    // host-testable proxy: drive the SAME `Decoder` `run_app.zig` drives, WITHOUT ever calling
    // `flush()` (the direct model of "readByte never went idle") and show the decoder is stuck.
    const et = prism.enix_term;
    var dec = et.Decoder{};
    const r = dec.feed(0x1b);
    try testing.expect(r == .pending); // NOT `.key` — nothing for enixRouteKey to route yet
    try testing.expect(dec.state == .esc); // parked, waiting on a continuation byte OR an explicit flush()
    // No more input ever arrives (a genuinely blocked `u.read` never returns AT ALL, so `runEnixTerminal`
    // never reaches its next statement either) — the decoder cannot resolve itself; `state` never changes
    // on its own. The ONLY resolution is `flush()`, reachable in production ONLY via readByte reporting
    // idle (null) — which `tuiReadByteIo`'s fix (a `u.readDeadline` deadline read, prismsh.zig) restores.
    try testing.expectEqual(prism.Keystroke.key(.escape), dec.flush().?);
    try testing.expect(dec.state == .ground); // resolved — the path BUG-1's fix makes reachable in prod
}

test "runEnixTerminal: returns error.EnixTerminalGeometryMismatch when opts.width/height disagree with back.w/back.h (NIT-7)" {
    var a = prism.TextBlock.init("a");
    const root = &a.control;

    const w: u16 = 10;
    const h: u16 = 3;
    var front = try prism.Surface.init(testing.allocator, w, h);
    defer front.deinit(testing.allocator);
    var back = try prism.Surface.init(testing.allocator, w, h);
    defer back.deinit(testing.allocator);

    var force_full: bool = true; // geometry check fails before the loop ever reads this — value unused
    const result = runEnixTerminal(root, .{
        .width = w + 1, // deliberately mismatched against back.w
        .height = h,
        .enix_terminal = .{
            .io = .{ .ctx = null, .write = FakeIo.write, .readByte = FakeIo.readByte, .now = zeroNow },
            .front = &front,
            .back = &back,
            .force_full = &force_full,
        },
    });
    try testing.expectError(error.EnixTerminalGeometryMismatch, result);
}

test "runEnixTerminal: returns error.EnixTerminalGeometryMismatch when front and back disagree with EACH OTHER, even though back matches opts.width/height (RISK-3)" {
    // Before RISK-3's fix the check only compared `back` against `opts.width`/`opts.height` — a `front`
    // sized differently from `back` (both individually matching some check, or `front` simply built
    // wrong by the caller) sailed through, and `enix_term.present` only ever swaps `.cells` between the
    // two (never `.w`/`.h`), so the SHORTER buffer would eventually back the LARGER declared dimensions
    // on an odd present, indexing past the end.
    var a = prism.TextBlock.init("a");
    const root = &a.control;

    const w: u16 = 10;
    const h: u16 = 3;
    var front = try prism.Surface.init(testing.allocator, w - 1, h); // deliberately narrower than back
    defer front.deinit(testing.allocator);
    var back = try prism.Surface.init(testing.allocator, w, h);
    defer back.deinit(testing.allocator);

    var force_full: bool = true; // geometry check fails before the loop ever reads this — value unused
    const result = runEnixTerminal(root, .{
        .width = w, // agrees with back.w/back.h...
        .height = h,
        .enix_terminal = .{
            .io = .{ .ctx = null, .write = FakeIo.write, .readByte = FakeIo.readByte, .now = zeroNow },
            .front = &front, // ...but NOT with front.w
            .back = &back,
            .force_full = &force_full,
        },
    });
    try testing.expectError(error.EnixTerminalGeometryMismatch, result);
}

// ── cell + framebuffer integration tests ────────────────────────────────────────────────────────────
// These tests build a small widget tree, render it through the CELL projection (a Surface), then render
// the same surface through the FRAMEBUFFER (pixel) projection, and assert they agree on dimensions and
// content (same text positions in both projections). This exercises the full path that the Enix M1
// windowed present uses: cell layout → cell render → rasterize → pixels.

const Scheduler = prism.Scheduler;
const Surface = prism.Surface;

/// Shared tree for the integration tests: a Card with a TextBlock body. Held on the stack in a struct
/// so both the cell and fb render can walk the same live tree.
const CardHolder = struct {
    body: prism.TextBlock,
    card: prism.Card,
};

test "cell+fb integration: Card renders consistently across projections — dimensions agree" {
    // A 20×6 cell surface to render into.
    const W: u16 = 20;
    const H: u16 = 6;

    var h = CardHolder{
        .body = prism.TextBlock.init("hello"),
        .card = undefined,
    };
    h.card = prism.Card.init("Title", &h.body.control);

    // ── cell projection ───────────────────────────────────────────────────────────────────────────
    var surf = try Surface.init(testing.allocator, W, H);
    defer surf.deinit(testing.allocator);

    _ = h.card.control.measure(.{ .w = W, .h = H }, prism.layout.cell);
    h.card.control.arrange(.{ .x = 0, .y = 0, .w = W, .h = H });
    h.card.control.render(&surf);

    // The card should have used the whole 20×6 allocation (arrange sets the rect to what we passed).
    try testing.expectEqual(@as(u16, W), h.card.control.rect.w);
    try testing.expectEqual(@as(u16, H), h.card.control.rect.h);

    // Cell (0,0) is the top-left corner of the frame (a box-drawing glyph, not blank).
    try testing.expect(surf.at(0, 0).glyph().len > 0);
    // The title appears in the first interior row (y=1, x=1).
    try testing.expectEqualStrings("T", surf.at(1, 1).glyph());

    // ── framebuffer projection ────────────────────────────────────────────────────────────────────
    const font = prism.framebuffer.font8x8;
    const px_w: u32 = @as(u32, W) * font.cellW(); // 20 * 8 = 160
    const px_h: u32 = @as(u32, H) * font.cellH(); //  6 * 8 = 48
    const pixels = try testing.allocator.alloc(u32, px_w * px_h);
    defer testing.allocator.free(pixels);
    @memset(pixels, 0);

    const fb = try prism.framebuffer.Framebuffer.init(pixels, px_w, px_h, px_w);
    prism.framebuffer.present(&surf, fb, font, &prism.framebuffer.default_palette);

    // The pixel dimensions must match the cell dimensions × the font cell size.
    try testing.expectEqual(px_w, fb.width);
    try testing.expectEqual(px_h, fb.height);

    // At least one pixel must be non-black (the frame glyphs / title text).
    const black = prism.framebuffer.default_palette[prism.framebuffer.paletteIndex(.default, true)];
    var any_lit: bool = false;
    for (pixels) |p| {
        if (p != black) {
            any_lit = true;
            break;
        }
    }
    try testing.expect(any_lit);
}

test "cell+fb integration: Card without title — body placed at y=1 in both projections" {
    // A Card without a title row: the body child is placed at row y=1 (border) rather than y=2
    // (border + title). Both cell and pixel projections must agree on that placement.
    const W: u16 = 15;
    const H: u16 = 5;

    var h = CardHolder{
        .body = prism.TextBlock.init("body"),
        .card = undefined,
    };
    h.card = prism.Card.init("", &h.body.control); // no title

    var surf = try Surface.init(testing.allocator, W, H);
    defer surf.deinit(testing.allocator);

    _ = h.card.control.measure(.{ .w = W, .h = H }, prism.layout.cell);
    h.card.control.arrange(.{ .x = 0, .y = 0, .w = W, .h = H });
    h.card.control.render(&surf);

    // Body child must be at y=1 (no title row).
    try testing.expectEqual(@as(u16, 1), h.body.control.rect.y);
    // The cell at (1, 1) should hold the first char of "body".
    try testing.expectEqualStrings("b", surf.at(1, 1).glyph());

    // Render to pixels and confirm the "b" glyph lands in the expected pixel region (cell (1,1) →
    // px x=[8..16), y=[8..16)) — at least one pixel in that block is non-background.
    const font = prism.framebuffer.font8x8;
    const px_w: u32 = @as(u32, W) * font.cellW();
    const px_h: u32 = @as(u32, H) * font.cellH();
    const pixels = try testing.allocator.alloc(u32, px_w * px_h);
    defer testing.allocator.free(pixels);
    @memset(pixels, 0);
    const fb = try prism.framebuffer.Framebuffer.init(pixels, px_w, px_h, px_w);
    prism.framebuffer.present(&surf, fb, font, &prism.framebuffer.default_palette);

    // The body text glyph "b" is in cell (1,1) → pixel rows 8..16, cols 8..16. The "b" glyph has
    // lit pixels (it is not blank). Check those px rows for any foreground pixel.
    const bg = prism.framebuffer.default_palette[prism.framebuffer.paletteIndex(.default, true)];
    var found: bool = false;
    var py: u32 = 8;
    while (py < 16 and !found) : (py += 1) {
        var px: u32 = 8;
        while (px < 16 and !found) : (px += 1) {
            if (pixels[py * px_w + px] != bg) found = true;
        }
    }
    try testing.expect(found);
}

test "cell+fb integration: same tree produces same cell layout across two render calls" {
    // Idempotency: rendering the same arranged tree into two cell Surfaces yields identical cells.
    // This is the base correctness invariant — if it fails the rendering is non-deterministic.
    const W: u16 = 18;
    const H: u16 = 7;

    var body = prism.TextBlock.init("hi world");
    var card = prism.Card.init("Hdr", &body.control);

    _ = card.control.measure(.{ .w = W, .h = H }, prism.layout.cell);
    card.control.arrange(.{ .x = 0, .y = 0, .w = W, .h = H });

    var s1 = try Surface.init(testing.allocator, W, H);
    defer s1.deinit(testing.allocator);
    var s2 = try Surface.init(testing.allocator, W, H);
    defer s2.deinit(testing.allocator);

    card.control.render(&s1);
    card.control.render(&s2);

    var row: u16 = 0;
    while (row < H) : (row += 1) {
        var col: u16 = 0;
        while (col < W) : (col += 1) {
            try testing.expectEqualStrings(s1.at(col, row).glyph(), s2.at(col, row).glyph());
            try testing.expectEqual(s1.at(col, row).fg, s2.at(col, row).fg);
        }
    }
}

// Frame time (01M8QEP4AV): the tick's `now` is the caller-supplied `Io.now`, read once per iteration.
const ClockedIo = struct {
    readings: []const u64,
    plan: []const prism.enix_term.ReadOutcome,
    reads: usize = 0,
    idx: usize = 0,
    /// `idx` (how many reads had happened) at each `write`: a write with idx N happened in iteration N+1.
    writes_at: [8]usize = undefined,
    writes: usize = 0,

    fn now(ctx: ?*anyopaque) prism.Instant {
        const self: *ClockedIo = @ptrCast(@alignCast(ctx.?));
        const v = self.readings[@min(self.reads, self.readings.len - 1)];
        self.reads += 1;
        return prism.Instant.fromMicros(v);
    }
    fn readByte(ctx: ?*anyopaque) prism.enix_term.ReadOutcome {
        const self: *ClockedIo = @ptrCast(@alignCast(ctx.?));
        const o = self.plan[self.idx];
        self.idx += 1;
        return o;
    }
    fn write(ctx: ?*anyopaque, _: []const u8) void {
        const self: *ClockedIo = @ptrCast(@alignCast(ctx.?));
        if (self.writes < self.writes_at.len) self.writes_at[self.writes] = self.idx;
        self.writes += 1;
    }
};

var tick_prev: ?prism.Instant = null;
var tick_count: u32 = 0;
var tick_since_us: u64 = 0;
var tick_text: ?*prism.TextBlock = null;

fn recordSince(_: ?*anyopaque, tk: prism.Tick) void {
    tick_count += 1;
    if (tick_prev) |p| {
        if (tick_count == 2) tick_since_us = tk.now.since(p).us();
    }
    tick_prev = tk.now;
    if (tick_count == 2) {
        if (tick_text) |t| {
            t.text.local = "changed";
            t.control.invalidate(.visual);
        }
    }
}

fn runClocked(readings: []const u64, plan: []const prism.enix_term.ReadOutcome, io: *ClockedIo) !void {
    var tb = prism.TextBlock.init("x");
    tick_text = &tb;
    defer tick_text = null;
    var front = try prism.Surface.init(testing.allocator, 10, 3);
    defer front.deinit(testing.allocator);
    var back = try prism.Surface.init(testing.allocator, 10, 3);
    defer back.deinit(testing.allocator);
    io.* = .{ .readings = readings, .plan = plan };
    var force_full: bool = true;
    tick_prev = null;
    tick_count = 0;
    tick_since_us = 0;
    try runEnixTerminal(&tb.control, .{
        .width = 10,
        .height = 3,
        .on_tick = recordSince,
        .enix_terminal = .{
            .io = .{ .ctx = io, .write = ClockedIo.write, .readByte = ClockedIo.readByte, .now = ClockedIo.now },
            .front = &front,
            .back = &back,
            .force_full = &force_full,
        },
    });
}

test "runEnixTerminal: the tick's now is the Io clock, and two ticks 150 us apart differ by 150" {
    var io: ClockedIo = undefined;
    try runClocked(&.{ 100, 250 }, &.{ .idle, .quit }, &io);
    try testing.expectEqual(@as(u32, 2), tick_count);
    try testing.expectEqual(@as(u64, 150), tick_since_us);
}

test "runEnixTerminal: a constant clock gives a zero since" {
    var io: ClockedIo = undefined;
    try runClocked(&.{100}, &.{ .idle, .quit }, &io);
    try testing.expectEqual(@as(u32, 2), tick_count);
    try testing.expectEqual(@as(u64, 0), tick_since_us);
}

test "runEnixTerminal: a tick that dirties a control is painted on the same iteration" {
    var io: ClockedIo = undefined;
    try runClocked(&.{ 100, 250 }, &.{ .idle, .quit }, &io);
    // Writes at idx 0 are the first frame (iteration 1); the tick-dirtied repaint is iteration 2, whose
    // `readByte` has not yet run, so it is stamped idx 1.
    var saw_second = false;
    for (io.writes_at[0..@min(io.writes, io.writes_at.len)]) |at| {
        if (at == 1) saw_second = true;
    }
    try testing.expect(saw_second);
}

/// Like `typeIntoEnix`, but the input is an outcome plan that may hold `.idle` reads (the plan ends in `.quit`).
fn typeIntoEnixPlan(plan: []const prism.enix_term.ReadOutcome, out: *prism.TextInput) !void {
    var kids = [_]*prism.Control{&out.control};
    var panel = prism.StackPanel.init(&kids);
    var front = try prism.Surface.init(testing.allocator, 10, 3);
    defer front.deinit(testing.allocator);
    var back = try prism.Surface.init(testing.allocator, 10, 3);
    defer back.deinit(testing.allocator);
    var io_state = ScriptedIo{ .plan = plan };
    var force_full: bool = true;
    try runEnixTerminal(&panel.control, .{
        .width = 10,
        .height = 3,
        .focus_items = &kids,
        .enix_terminal = .{
            .io = .{ .ctx = &io_state, .write = ScriptedIo.write, .readByte = ScriptedIo.readByte, .now = zeroNow },
            .front = &front,
            .back = &back,
            .force_full = &force_full,
        },
    });
}

test "runEnixTerminal: a UTF-8 sequence split across an idle read assembles; a truncated one flushes after a bounded wait" {
    var t = prism.TextInput.init();
    try typeIntoEnixPlan(&.{ .{ .byte = 0xC3 }, .idle, .{ .byte = 0xA9 }, .quit }, &t);
    try testing.expectEqualStrings("é", t.slice());
    var u = prism.TextInput.init();
    try typeIntoEnixPlan(&.{ .{ .byte = 0xE3 }, .idle, .idle, .{ .byte = 0x81 }, .idle, .{ .byte = 0x82 }, .quit }, &u);
    try testing.expectEqualStrings("あ", u.slice());
    // Truncated, then the next byte arrives: U+FFFD, and that byte still lands.
    var v = prism.TextInput.init();
    try typeIntoEnixPlan(&.{ .{ .byte = 0xC3 }, .idle, .{ .byte = 'x' }, .quit }, &v);
    try testing.expectEqualStrings("\u{FFFD}x", v.slice());
    // Truncated, then silence: the wait is bounded, so the sequence flushes to U+FFFD.
    var w = prism.TextInput.init();
    var plan: [prism.enix_term.utf8_idle_flush + 2]prism.enix_term.ReadOutcome = undefined;
    plan[0] = .{ .byte = 0xC3 };
    for (plan[1 .. 1 + prism.enix_term.utf8_idle_flush]) |*o| o.* = .idle;
    plan[1 + prism.enix_term.utf8_idle_flush] = .quit;
    try typeIntoEnixPlan(&plan, &w);
    try testing.expectEqualStrings("\u{FFFD}", w.slice());
}

/// Type `script` into a focused TextInput through `runEnixTerminal` (the script ends in `.quit`); the
/// typed text lands in `out`.
fn typeIntoEnix(script: []const u8, out: *prism.TextInput) !void {
    var kids = [_]*prism.Control{&out.control};
    var panel = prism.StackPanel.init(&kids);
    var front = try prism.Surface.init(testing.allocator, 10, 3);
    defer front.deinit(testing.allocator);
    var back = try prism.Surface.init(testing.allocator, 10, 3);
    defer back.deinit(testing.allocator);
    var io_state = FakeIo{ .script = script };
    var force_full: bool = true;
    try runEnixTerminal(&panel.control, .{
        .width = 10,
        .height = 3,
        .focus_items = &kids,
        .enix_terminal = .{
            .io = .{ .ctx = &io_state, .write = FakeIo.write, .readByte = FakeIo.readByte, .now = zeroNow },
            .front = &front,
            .back = &back,
            .force_full = &force_full,
        },
    });
}

test "runEnixTerminal: UTF-8 typed text is assembled into scalars before routing (01M8QEP4G)" {
    var t = prism.TextInput.init();
    try typeIntoEnix(&.{ 0xC3, 0xA9 }, &t); // é
    try testing.expectEqualStrings("é", t.slice());
    var u = prism.TextInput.init();
    try typeIntoEnix(&.{ 0xE3, 0x81, 0x82 }, &u); // あ
    try testing.expectEqualStrings("あ", u.slice());
    var v = prism.TextInput.init();
    try typeIntoEnix(&.{ 0xA9, 'x' }, &v); // a lone continuation, then ASCII still arrives
    try testing.expectEqualStrings("\u{FFFD}x", v.slice());
    var w = prism.TextInput.init();
    try typeIntoEnix(&.{ 0xC3, 'x' }, &w); // a broken sequence re-feeds the breaking byte
    try testing.expectEqualStrings("\u{FFFD}x", w.slice());
}

// ── opt-in mouse (01M8QSBE8) ────────────────────────────────────────────────────────────────────────

var mouse_clicks: u32 = 0;

/// `FakeIo`'s script reader, keeping only the first and the last write (a frame's delta outgrows a
/// whole-output buffer).
const MouseIo = struct {
    script: []const u8,
    idx: usize = 0,
    first: [64]u8 = undefined,
    first_len: usize = 0,
    last: [64]u8 = undefined,
    last_len: usize = 0,
    writes: u32 = 0,

    fn readByte(ctx: ?*anyopaque) prism.enix_term.ReadOutcome {
        const self: *MouseIo = @ptrCast(@alignCast(ctx.?));
        if (self.idx >= self.script.len) return .quit;
        self.idx += 1;
        return .{ .byte = self.script[self.idx - 1] };
    }
    fn write(ctx: ?*anyopaque, bytes: []const u8) void {
        const self: *MouseIo = @ptrCast(@alignCast(ctx.?));
        const n = @min(bytes.len, 64);
        if (self.writes == 0) {
            @memcpy(self.first[0..n], bytes[0..n]);
            self.first_len = n;
        }
        self.writes += 1;
        @memcpy(self.last[0..n], bytes[0..n]);
        self.last_len = n;
    }
};
fn countClick(_: *prism.Control, _: ?*anyopaque) void {
    mouse_clicks += 1;
}

test "runEnixTerminal (mouse): a scripted session wheel-scrolls a ScrollViewer and clicks a Button on release; reporting is on for the run and off at the end" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const rows = try arena.allocator().alloc(prism.TextBlock, 20);
    const row_kids = try arena.allocator().alloc(*prism.Control, 20);
    for (rows, row_kids, 0..) |*r, *k, i| {
        r.* = prism.TextBlock.init(if (i % 2 == 0) "even" else "odd");
        k.* = &r.control;
    }
    var col = prism.StackPanel.init(row_kids);
    var sv = prism.ScrollViewer.init(testing.allocator, &col.control);
    defer sv.deinit();
    mouse_clicks = 0;
    var btn = prism.Button.init("Go", &.{.{ .verb = .invoke, .handler = countClick }});
    var kids = [_]*prism.Control{ &btn.control, &sv.control };
    var panel = prism.StackPanel.init(&kids);

    const w: u16 = 12;
    const h: u16 = 6;
    var front = try prism.Surface.init(testing.allocator, w, h);
    defer front.deinit(testing.allocator);
    var back = try prism.Surface.init(testing.allocator, w, h);
    defer back.deinit(testing.allocator);

    // Two wheel-down detents over the viewer (row 3), then a press and a release on the button (row 0).
    var io_state = MouseIo{ .script = "\x1b[<65;2;4M\x1b[<65;2;4M\x1b[<0;2;1M\x1b[<0;2;1m" };
    var force_full: bool = true;
    try runEnixTerminal(&panel.control, .{
        .width = w,
        .height = h,
        .mouse = true,
        .enix_terminal = .{
            .io = .{ .ctx = &io_state, .write = MouseIo.write, .readByte = MouseIo.readByte, .now = zeroNow },
            .front = &front,
            .back = &back,
            .force_full = &force_full,
        },
    });
    try testing.expectEqual(@as(u16, 2), sv.scroll_y);
    try testing.expectEqual(@as(u32, 1), mouse_clicks);
    // A terminal sends no leave: the router drops the hover after the release, so the Button is not left
    // drawn hovered.
    try testing.expect(!btn.control.sem_state.hovered);
    try testing.expectEqualStrings(prism.enix_term.mouse_on, io_state.first[0..io_state.first_len]);
    try testing.expectEqualStrings(prism.enix_term.mouse_off, io_state.last[0..io_state.last_len]);
}

test "runEnixTerminal (mouse): a press with no release does not click" {
    mouse_clicks = 0;
    var btn = prism.Button.init("Go", &.{.{ .verb = .invoke, .handler = countClick }});
    const w: u16 = 12;
    const h: u16 = 2;
    var front = try prism.Surface.init(testing.allocator, w, h);
    defer front.deinit(testing.allocator);
    var back = try prism.Surface.init(testing.allocator, w, h);
    defer back.deinit(testing.allocator);
    var io_state = FakeIo{ .script = "\x1b[<0;2;1M" };
    var force_full: bool = true;
    try runEnixTerminal(&btn.control, .{
        .width = w,
        .height = h,
        .mouse = true,
        .enix_terminal = .{
            .io = .{ .ctx = &io_state, .write = FakeIo.write, .readByte = FakeIo.readByte, .now = zeroNow },
            .front = &front,
            .back = &back,
            .force_full = &force_full,
        },
    });
    try testing.expectEqual(@as(u32, 0), mouse_clicks);
}

test "runEnixTerminal (mouse off): the enable bytes are never written, and a report is swallowed without a pointer or a key" {
    var a = prism.TextBlock.init("a");
    a.control.on_keystroke = routeKeyHandler;
    var other = prism.TextBlock.init("x");
    var kids = [_]*prism.Control{ &a.control, &other.control };
    var panel = prism.StackPanel.init(&kids);
    const w: u16 = 12;
    const h: u16 = 3;
    var front = try prism.Surface.init(testing.allocator, w, h);
    defer front.deinit(testing.allocator);
    var back = try prism.Surface.init(testing.allocator, w, h);
    defer back.deinit(testing.allocator);
    route_key_hits = 0;
    var io_state = FakeIo{ .script = "\x1b[<65;2;1M\x1b[<0;2;1M" };
    var force_full: bool = true;
    try runEnixTerminal(&panel.control, .{
        .width = w,
        .height = h,
        .focus_items = &kids,
        .enix_terminal = .{
            .io = .{ .ctx = &io_state, .write = FakeIo.write, .readByte = FakeIo.readByte, .now = zeroNow },
            .front = &front,
            .back = &back,
            .force_full = &force_full,
        },
    });
    try testing.expect(std.mem.find(u8, io_state.sink(), "\x1b[?1002") == null);
    try testing.expect(std.mem.find(u8, io_state.sink(), "\x1b[?1006") == null);
    try testing.expectEqual(@as(u32, 0), route_key_hits); // no stray '6', '5', 'M' keys
}

test "runEnixTerminal (mouse): a malformed report yields no pointer and no stray keys; Escape, Alt-key and arrows keep their meaning" {
    var a = prism.TextBlock.init("a");
    var b = prism.TextBlock.init("b");
    a.control.on_keystroke = declineKeyHandler;
    b.control.on_keystroke = declineKeyHandler;
    var kids = [_]*prism.Control{ &a.control, &b.control };
    var panel = prism.StackPanel.init(&kids);
    const w: u16 = 12;
    const h: u16 = 3;
    var front = try prism.Surface.init(testing.allocator, w, h);
    defer front.deinit(testing.allocator);
    var back = try prism.Surface.init(testing.allocator, w, h);
    defer back.deinit(testing.allocator);
    route_key_hits = 0;
    const O = prism.enix_term.ReadOutcome;
    // A malformed report (a non-numeric parameter byte) and one missing a field, then 'a'; an Up arrow with
    // mouse on; a report cut off by an Up arrow; then Alt-x (a chord nobody takes: routed to the control, which declines it), and last a
    // lone Escape that goes idle, which resolves to an unclaimed Escape and quits, exactly as with mouse off.
    const plan = [_]O{
        .{ .byte = 0x1b }, .{ .byte = '[' },  .{ .byte = '<' }, .{ .byte = '6' }, .{ .byte = ':' }, .{ .byte = ';' },  .{ .byte = '1' }, .{ .byte = ';' }, .{ .byte = '1' },  .{ .byte = 'M' },
        .{ .byte = 0x1b }, .{ .byte = '[' },  .{ .byte = '<' }, .{ .byte = '6' }, .{ .byte = ';' }, .{ .byte = '1' },  .{ .byte = 'M' }, .{ .byte = 'a' }, .{ .byte = 0x1b }, .{ .byte = '[' },
        .{ .byte = 'A' },  .{ .byte = 0x1b }, .{ .byte = '[' }, .{ .byte = '<' }, .{ .byte = '6' }, .{ .byte = 0x1b }, .{ .byte = '[' }, .{ .byte = 'A' }, .{ .byte = 0x1b }, .{ .byte = 'x' },
        .{ .byte = 0x1b }, .idle,
    };
    var io_state = ScriptedIo{ .plan = &plan };
    var force_full: bool = true;
    try runEnixTerminal(&panel.control, .{
        .width = w,
        .height = h,
        .focus_items = &kids,
        .mouse = true,
        .enix_terminal = .{
            .io = .{ .ctx = &io_state, .write = ScriptedIo.write, .readByte = ScriptedIo.readByte, .now = zeroNow },
            .front = &front,
            .back = &back,
            .force_full = &force_full,
        },
    });
    try testing.expectEqual(plan.len, io_state.idx); // nothing before the final Escape quit early
    try testing.expectEqual(@as(u32, 5), route_key_hits); // the plain 'a', the two Up arrows (offered, declined), Alt-x as a chord, then the final Escape
    try testing.expect(a.control.focused); // both declined Ups moved the two-item ring: back where it began
}

var chord_edges: u32 = 0;
var chord_last: prism.KeyEdge = undefined;
fn recordEdge(_: *prism.Control, e: prism.KeyEdge) bool {
    if (e.action == .down) chord_edges += 1;
    chord_last = e;
    return true;
}

test "runEnixTerminal: a Ctrl+Right chord reaches the focused control's on_key_edge, not on_keystroke; plain Right does not (01M93SW0Q)" {
    var a = prism.TextBlock.init("a");
    a.control.on_keystroke = declineKeyHandler;
    a.control.on_key_edge = recordEdge;
    var kids = [_]*prism.Control{&a.control};
    var panel = prism.StackPanel.init(&kids);
    const w: u16 = 12;
    const h: u16 = 3;
    var front = try prism.Surface.init(testing.allocator, w, h);
    defer front.deinit(testing.allocator);
    var back = try prism.Surface.init(testing.allocator, w, h);
    defer back.deinit(testing.allocator);
    route_key_hits = 0;
    chord_edges = 0;
    var io_state = FakeIo{ .script = "\x1b[1;5C\x1b[C\x1bx" };
    var force_full: bool = true;
    try runEnixTerminal(&panel.control, .{
        .width = w,
        .height = h,
        .focus_items = &kids,
        .enix_terminal = .{
            .io = .{ .ctx = &io_state, .write = FakeIo.write, .readByte = FakeIo.readByte, .now = zeroNow },
            .front = &front,
            .back = &back,
            .force_full = &force_full,
        },
    });
    try testing.expectEqual(@as(u32, 2), chord_edges); // Ctrl+Right and Alt+x
    try testing.expectEqual(prism.Key.x, chord_last.key); // (the synthetic up of Alt+x is the last edge)
    try testing.expect(chord_last.mods.alt and chord_last.synthetic);
    try testing.expectEqual(@as(u32, 1), route_key_hits); // only the plain Right reached on_keystroke
}

var chord_seen: ?prism.Keystroke = null;
fn recordChord(_: *prism.Control, ks: prism.Keystroke) bool {
    chord_seen = ks;
    return true;
}

test "runEnixTerminal: with no edge consumer, Ctrl+Right reaches the focused control's on_keystroke as the same chord" {
    var a = prism.TextBlock.init("a");
    a.control.on_keystroke = recordChord;
    var kids = [_]*prism.Control{&a.control};
    var panel = prism.StackPanel.init(&kids);
    const w: u16 = 12;
    const h: u16 = 3;
    var front = try prism.Surface.init(testing.allocator, w, h);
    defer front.deinit(testing.allocator);
    var back = try prism.Surface.init(testing.allocator, w, h);
    defer back.deinit(testing.allocator);
    chord_seen = null;
    var io_state = FakeIo{ .script = "\x1b[1;5C" };
    var force_full: bool = true;
    try runEnixTerminal(&panel.control, .{
        .width = w,
        .height = h,
        .focus_items = &kids,
        .enix_terminal = .{
            .io = .{ .ctx = &io_state, .write = FakeIo.write, .readByte = FakeIo.readByte, .now = zeroNow },
            .front = &front,
            .back = &back,
            .force_full = &force_full,
        },
    });
    try testing.expectEqual(@as(?prism.Keystroke, prism.Keystroke.with(.arrow_right, .{ .ctrl = true })), chord_seen);
}

var claimed_keys: u32 = 0;
fn claimAllKeys(_: *prism.Control, _: prism.Keystroke) bool {
    claimed_keys += 1;
    return true;
}

test "runEnixTerminal (mouse): an Escape directly before a mouse report types nothing (the second ESC opens the report)" {
    var a = prism.TextBlock.init("a");
    a.control.on_keystroke = claimAllKeys;
    var kids = [_]*prism.Control{&a.control};
    var panel = prism.StackPanel.init(&kids);
    const w: u16 = 12;
    const h: u16 = 3;
    var front = try prism.Surface.init(testing.allocator, w, h);
    defer front.deinit(testing.allocator);
    var back = try prism.Surface.init(testing.allocator, w, h);
    defer back.deinit(testing.allocator);
    claimed_keys = 0;
    // Escape, then a drag report, then a wheel report: the Escape is the only key.
    var io_state = FakeIo{ .script = "\x1b\x1b[<32;5;1M\x1b[<64;5;1M" };
    var force_full: bool = true;
    try runEnixTerminal(&panel.control, .{
        .width = w,
        .height = h,
        .focus_items = &kids,
        .mouse = true,
        .enix_terminal = .{
            .io = .{ .ctx = &io_state, .write = FakeIo.write, .readByte = FakeIo.readByte, .now = zeroNow },
            .front = &front,
            .back = &back,
            .force_full = &force_full,
        },
    });
    try testing.expectEqual(@as(u32, 1), claimed_keys);
}

test "terminalOptions: the hosted terminal arm forwards raw_arrows, both ways (01M8Y1HC6)" {
    try testing.expect(terminalOptions(.{ .raw_arrows = true }).raw_arrows);
    try testing.expect(!terminalOptions(.{ .raw_arrows = false }).raw_arrows);
}

// ── the Enix arm honours the shared options and runs the shared pump (01M970B91) ─────────────────────

var hook_log: [16]prism.Keystroke = undefined;
var hook_n: usize = 0;
fn logHook(_: ?*anyopaque, ks: prism.Keystroke) bool {
    if (hook_n < hook_log.len) hook_log[hook_n] = ks;
    hook_n += 1;
    return true;
}

/// A hosted-shaped source (what `terminal.Terminal.readByte` is to the pump) over a plan of outcomes; `.quit` at its end.
const PlanSource = struct {
    plan: []const prism.enix_term.ReadOutcome,
    idx: usize = 0,
    pub fn readByte(self: *PlanSource) prism.enix_term.ReadOutcome {
        if (self.idx >= self.plan.len) return .quit;
        defer self.idx += 1;
        return self.plan[self.idx];
    }
};

fn bytesOutcomes(comptime s: []const u8) [s.len]prism.enix_term.ReadOutcome {
    var out: [s.len]prism.enix_term.ReadOutcome = undefined;
    for (s, 0..) |c, i| out[i] = .{ .byte = c };
    return out;
}

/// ESC + a UTF-8 scalar, then a half CSI left open across two idle polls, then 'a', then Shift-Tab: what both arms must route identically.
const parity_plan = bytesOutcomes("\x1b\xc3\xb6") ++ bytesOutcomes("\x1b[") ++ [_]prism.enix_term.ReadOutcome{ .idle, .idle } ++ bytesOutcomes("a\x1b[Z");

fn expectParityKeys(got: []const prism.Keystroke) !void {
    try testing.expectEqual(@as(usize, 3), got.len);
    try testing.expectEqual(prism.Keystroke.char(0xF6), got[0]); // ESC + C3 B6: the text, no Escape, no U+FFFD
    try testing.expectEqual(prism.Keystroke.char('a'), got[1]); // the abandoned CSI did not swallow it
    try testing.expectEqual(prism.Keystroke.with(.tab, .{ .shift = true }), got[2]);
}

test "parity: one byte script routes the same keys through the pump from a hosted-shaped source and through the Enix arm" {
    var tb = prism.TextBlock.init("x");
    // The hosted shape: `pumpInput` over a terminal-like source, as terminal.zig's loop calls it.
    {
        const items = [_]*prism.Control{&tb.control};
        var ring = prism.FocusRing.init(&items);
        var router = prism.PointerRouter{ .buttonless_motion = false };
        var st = prism.enix_term.InputState{};
        var src = PlanSource{ .plan = &parity_plan };
        hook_n = 0;
        const host = prism.enix_term.InputHost{ .hook = .{ .f = logHook }, .ring = &ring, .router = &router, .root = &tb.control };
        while (prism.enix_term.pumpInput(&src, &st, host) != .quit) {}
        try expectParityKeys(hook_log[0..hook_n]);
    }
    // The Enix shape: `runEnixTerminal` over an `Io`.
    {
        var front = try prism.Surface.init(testing.allocator, 10, 3);
        defer front.deinit(testing.allocator);
        var back = try prism.Surface.init(testing.allocator, 10, 3);
        defer back.deinit(testing.allocator);
        var plan = parity_plan ++ [_]prism.enix_term.ReadOutcome{.quit};
        var io_state = ScriptedIo{ .plan = &plan };
        var force_full = true;
        hook_n = 0;
        try runEnixTerminal(&tb.control, .{
            .width = 10,
            .height = 3,
            .on_keystroke = logHook,
            .enix_terminal = .{
                .io = .{ .ctx = &io_state, .write = ScriptedIo.write, .readByte = ScriptedIo.readByte, .now = zeroNow },
                .front = &front,
                .back = &back,
                .force_full = &force_full,
            },
        });
        try expectParityKeys(hook_log[0..hook_n]);
    }
}

var tick_quit_flag: bool = false;
fn tickSetsQuit(_: ?*anyopaque, _: prism.Tick) void {
    tick_quit_flag = true;
}

test "runEnixTerminal: quit_requested set from on_tick ends the loop on that iteration, before any read" {
    var tb = prism.TextBlock.init("x");
    var front = try prism.Surface.init(testing.allocator, 10, 3);
    defer front.deinit(testing.allocator);
    var back = try prism.Surface.init(testing.allocator, 10, 3);
    defer back.deinit(testing.allocator);
    var io_state = ScriptedIo{ .plan = &.{} }; // any read panics: the loop must end first
    var force_full = true;
    tick_quit_flag = false;
    try runEnixTerminalImpl(&tb.control, .{
        .width = 10,
        .height = 3,
        .on_tick = tickSetsQuit,
        .quit_requested = &tick_quit_flag,
        .enix_terminal = .{
            .io = .{ .ctx = &io_state, .write = ScriptedIo.write, .readByte = ScriptedIo.readByte, .now = zeroNow },
            .front = &front,
            .back = &back,
            .force_full = &force_full,
        },
    }, 4);
    try testing.expectEqual(@as(usize, 0), io_state.idx);
}

test "runEnixTerminal: the caller's ring is the loop's ring, and force_full is set on entry whatever the caller left" {
    var a = prism.Button.init("A", &.{});
    var b = prism.Button.init("B", &.{});
    var kids = [_]*prism.Control{ &a.control, &b.control };
    var panel = prism.StackPanel.init(&kids);
    var ring = prism.FocusRing.init(&kids);
    var front = try prism.Surface.init(testing.allocator, 10, 3);
    defer front.deinit(testing.allocator);
    var back = try prism.Surface.init(testing.allocator, 10, 3);
    defer back.deinit(testing.allocator);
    var io_state = FakeIo{ .script = "\t" }; // Tab, then the script ends (.quit)
    var force_full = false; // the caller forgot to arm it
    try runEnixTerminal(&panel.control, .{
        .width = 10,
        .height = 3,
        .ring = &ring, // no focus_items: only the shared ring can move
        .enix_terminal = .{
            .io = .{ .ctx = &io_state, .write = FakeIo.write, .readByte = FakeIo.readByte, .now = zeroNow },
            .front = &front,
            .back = &back,
            .force_full = &force_full,
        },
    });
    try testing.expectEqual(@as(usize, 1), ring.idx); // Tab moved the caller's ring
    try testing.expect(std.mem.indexOf(u8, io_state.sink(), "\x1b[2J") != null); // the first frame cleared and painted in full
}

test "runEnixTerminal: an arrow goes to the focused control and never moves focus, raw_arrows or not" {
    for ([_]bool{ true, false }) |raw| {
        var a = prism.Button.init("A", &.{});
        var b = prism.Button.init("B", &.{});
        a.control.on_keystroke = declineKeyHandler;
        var kids = [_]*prism.Control{ &a.control, &b.control };
        var panel = prism.StackPanel.init(&kids);
        var front = try prism.Surface.init(testing.allocator, 10, 3);
        defer front.deinit(testing.allocator);
        var back = try prism.Surface.init(testing.allocator, 10, 3);
        defer back.deinit(testing.allocator);
        var io_state = FakeIo{ .script = "\x1b[B" };
        var force_full = true;
        route_key_hits = 0;
        var ring = prism.FocusRing.init(&kids);
        try runEnixTerminal(&panel.control, .{
            .width = 10,
            .height = 3,
            .ring = &ring,
            .raw_arrows = raw,
            .enix_terminal = .{
                .io = .{ .ctx = &io_state, .write = FakeIo.write, .readByte = FakeIo.readByte, .now = zeroNow },
                .front = &front,
                .back = &back,
                .force_full = &force_full,
            },
        });
        try testing.expectEqual(@as(u32, 1), route_key_hits); // the control saw the arrow either way
        try testing.expectEqual(@as(usize, 0), ring.idx);
    }
}

test "runEnixTerminal: a half-open CSI is abandoned by an idle poll, so a later key is not swallowed (Enix arm item 6)" {
    var a = prism.Button.init("A", &.{});
    a.control.on_keystroke = routeKeyHandler;
    var kids = [_]*prism.Control{&a.control};
    var panel = prism.StackPanel.init(&kids);
    var front = try prism.Surface.init(testing.allocator, 10, 3);
    defer front.deinit(testing.allocator);
    var back = try prism.Surface.init(testing.allocator, 10, 3);
    defer back.deinit(testing.allocator);
    var plan = bytesOutcomes("\x1b[<0") ++ [_]prism.enix_term.ReadOutcome{ .idle, .idle } ++ bytesOutcomes("a") ++ [_]prism.enix_term.ReadOutcome{.quit};
    var io_state = ScriptedIo{ .plan = &plan };
    var force_full = true;
    route_key_hits = 0;
    try runEnixTerminal(&panel.control, .{
        .width = 10,
        .height = 3,
        .focus_items = &kids,
        .enix_terminal = .{
            .io = .{ .ctx = &io_state, .write = ScriptedIo.write, .readByte = ScriptedIo.readByte, .now = zeroNow },
            .front = &front,
            .back = &back,
            .force_full = &force_full,
        },
    });
    try testing.expectEqual(@as(u32, 1), route_key_hits); // the 'a'
}
