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
//! only when `builtin.os.tag == .windows` (it `@compileError`s elsewhere), so a Linux/macOS build never
//! pulls the Windows-only module. The host TTY (`prism_terminal`, hence `std.posix`/`std.os.windows`) is
//! available on the hosted OSes; it is `@import`ed only when `builtin.os.tag != .freestanding`, the same
//! shape as `win32`. On freestanding (Enix) the `terminal` mode instead drives `prism.enix_term` — the
//! in-place diff-present TUI driver — through caller-supplied I/O (`Options.enix_terminal`): this file
//! stays platform-free (no `ulib`, no syscalls), so the freestanding app supplies the write/readByte
//! fd-wiring and its own static front/back `Surface` storage (Enix prism apps run allocator-free), the
//! same shape `enix_term.zig`'s own doc comment describes and `prismtui.zig` demonstrates. (Landed
//! 01M0TM9H8 — the Enix arm was previously a stub; `enix_term.zig` existed but `runApp` never wired it.)
//!
//! See docs/rendering-projections.md and docs/TODO.md §"Multi-projection entry point".

const std = @import("std");
const builtin = @import("builtin");
const prism = @import("prism");

// `prism_terminal` needs a hosted TTY (`std.posix`/`std.os.windows` underneath `term_posix`/
// `term_windows`) — unavailable on a freestanding target (no OS to back it; `std.heap.page_allocator`
// hits the same wall below). Importing it unconditionally would break every freestanding build, so gate
// the `@import` itself, the same shape as `win32`. `void` on freestanding ⇒ the `.terminal` arm below
// never references it there (it drives `prism.enix_term` instead — see the module doc comment).
const terminal = if (builtin.os.tag == .freestanding) void else @import("prism_terminal");

// The win32 backend is Windows-only (its body `@compileError`s on any other target). Importing it
// unconditionally would break every non-Windows build, so gate the `@import` itself on the target OS.
// `void` on non-Windows ⇒ the `native` arm below is a stub there.
const win32 = if (builtin.os.tag == .windows) @import("prism_win32") else void;

/// The presentation projection to drive the one tree through. The *render* modes (`terminal`/`window`)
/// rasterize the SAME cell `Surface` two ways; `native` delegates to the OS widgets; `semantic` is the
/// cap-gated agent projection that rides alongside any of them (it's offered as a standalone mode here so
/// a headless agent harness can pick it, but a real app typically exposes it over a channel).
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
/// either keep it in-process (the test path) or dump it as a PPM to stdout (so the mode is observable
/// from a shell). On Enix this is where the M1 windowed-pixel present hooks in.
pub const WindowSink = enum {
    summary, // a one-line summary of the rasterized buffer's extent
    ppm, // a PPM image dump to stdout (redirectable)
    pixel, // M1-A: rasterize through the prism PixelSurface backend (truecolor, theme-resolved) — the
    // Enix windowed-PIXEL present path, host-exercised. The convergence point for the TTF atlas +
    // the TitleBar chrome (rendering-projections.md §2). Emits the same one-line summary as `summary`.
};

pub const Options = struct {
    /// The mode to run when no `--mode` flag is supplied (or `args` is null, e.g. freestanding/Enix).
    mode: Mode = .terminal,
    /// The process args to parse a `--mode {terminal,window,native,semantic}` flag from. Pass
    /// `init.args` from a `main(init: std.process.Init.Minimal)` (Zig 0.16's capability-passed args). Null
    /// ⇒ no flag parse, `mode` is used verbatim (a test or a fixed-projection / freestanding embed).
    args: ?std.process.Args = null,
    /// The cell grid the non-terminal render modes lay the tree out on (`terminal` queries the real TTY).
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
    /// Cap-set the `semantic` projection is rendered against (an agent's held caps).
    caps: prism.CapSet = .{},
    /// What `window` mode emits on the host (no compositor): a one-line summary or a PPM image to stdout.
    window_sink: WindowSink = .summary,
    /// Window title for `native` mode.
    title: []const u8 = "prism",
    /// Per-iteration app hook for the `terminal` and `native` loops (socket drains, keepalive cadences —
    /// see `prism_terminal.RunOptions.on_tick`, whose contract this forwards; native fires it from the
    /// sync timer's WM_TIMER before the dirty-control push).
    on_tick: ?*const fn (?*anyopaque) void = null,
    tick_ctx: ?*anyopaque = null,
    /// `terminal` mode on freestanding Enix (see the module doc comment and `EnixTerminal`). Required
    /// when `mode == .terminal` resolves on a freestanding target — `runApp` returns
    /// `error.MissingEnixTerminal` otherwise. Ignored on every hosted target.
    enix_terminal: ?EnixTerminal = null,
    /// Freestanding-Enix `.terminal` mode only: the arrow-key routing opt-out, mirroring `window.zig`'s
    /// `raw_arrows` (the windowed backend's own escape hatch from its default arrow→focus-move remap).
    /// `false` (default, prismtui's shape): arrows always move the `FocusRing` — never reach a control's
    /// `on_key`. `true`: arrows route to the FOCUSED control's `on_key` like any other key (Tab/Shift-Tab
    /// still cycle focus explicitly), so a control that decodes the arrow sentinels itself — e.g.
    /// `prism.Repl.onKey` intercepting 0xF002/0xF003 for command-history recall — gets to (prismsh-TUI,
    /// 01M0TMZ71). Ignored on every hosted target and outside `.terminal` mode.
    enix_raw_arrows: bool = false,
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
};

/// Build the platform-free `*Control` tree (the WHOLE program — VM/Signals/handlers/semantic face) and
/// drive it through the chosen projection. The author writes the tree once; `runApp` picks the backend.
///
/// `buildTree` is a function that, given an allocator, returns the tree root. It owns the tree's storage
/// (typically a struct it allocates + wires in place); `runApp` does not free it (the program exits when
/// the loop ends). The signature is generic so the caller can pass any builder
/// (`fn(Allocator) anyerror!*Control`).
pub fn runApp(buildTree: *const fn (std.mem.Allocator) anyerror!*prism.Control, opts: Options) !void {
    // `std.heap.page_allocator` does not exist on a freestanding target (no OS to back it — Zig demands
    // `std.options.page_size_max` there, which this repo never sets; referencing it, not just calling
    // it, is enough to fail the build). Every freestanding consumer builds its tree from static storage
    // and ignores this allocator (the `.terminal` arm below, the only mode wired for Enix today, never
    // allocates either), so a real value is unreachable — never dereferenced — there.
    const alloc: std.mem.Allocator = if (builtin.os.tag == .freestanding)
        .{ .ptr = undefined, .vtable = undefined }
    else
        std.heap.page_allocator;
    const root = try buildTree(alloc);

    // `--mode` flag parsing (`Options.args`/`modeFromArgs`) is a HOSTED-only feature: `std.process.Args`
    // has no freestanding leg — every Enix `runApp` caller leaves `opts.args = null` (there's no argv to
    // parse it from the way this dispatcher expects). The `if` here MUST be comptime (branching on
    // `builtin.os.tag`, not a runtime null-check on `opts.args`), or Zig still semantically analyzes
    // `modeFromArgs`'s body — including `std.process.Args.iterateAllocator`, which pulls in
    // `std.Io.Threaded` and references `posix.system.getrandom`/`IOV_MAX`, undefined on this freestanding
    // target — for EVERY freestanding `.terminal`-mode consumer, even though the branch is always
    // runtime-false there. A bare `if (opts.args) |a| …` (the original shape) is exactly that trap: it
    // reads like dead code on Enix but isn't comptime-dead, so it broke `prismtui`/`prismsh`'s bare
    // `zig build install` (no `-Dtest`) — caught building 01M0TMZ71, pre-existing since 01M0TM9H8 landed
    // (this dispatcher itself), fixed at the source per CLAUDE.md's "a defect you're already touching".
    const mode = if (builtin.os.tag == .freestanding)
        opts.mode
    else if (opts.args) |a|
        (try modeFromArgs(alloc, a)) orelse opts.mode
    else
        opts.mode;

    if (builtin.os.tag == .freestanding) {
        // Freestanding Enix only ever drives `.terminal` (the module doc comment: "the ONLY mode
        // wired for Enix today"). The other arms below (`window`/`native`/`semantic`) are
        // host-oriented conveniences — they call `std.debug.print`, which pulls in
        // `std.Io.Threaded`'s default random source (`posix.system.getrandom`/`IOV_MAX`), undefined
        // for this bespoke freestanding target. A `switch` on a RUNTIME `mode` value analyzes EVERY
        // arm regardless of which one executes, so merely reaching a `switch` that CONTAINS them —
        // even when every freestanding caller's `mode` is always `.terminal` at runtime — broke the
        // freestanding build (same shape as the `modeFromArgs` fix above; found building 01M0TMZ71,
        // pre-existing since 01M0TM9H8 landed this dispatcher). This early return under a COMPTIME
        // `if`, not a runtime mode check, is what actually keeps the switch below unanalyzed here —
        // the same mechanism the old `.terminal`-arm freestanding/hosted split already relied on.
        return runEnixTerminal(root, opts);
    }

    switch (mode) {
        .terminal => {
            const focus = if (opts.focus_from) |f| f(root) else opts.focus_items;
            try terminal.runOpts(root, focus, .{ .on_tick = opts.on_tick, .tick_ctx = opts.tick_ctx });
        },
        .window => try runWindow(alloc, root, opts),
        .native => try runNative(root, opts),
        .semantic => try runSemantic(root, opts),
    }
}

/// The freestanding-Enix arm of `.terminal` mode — see `Options.enix_terminal`. Drives
/// `prism.enix_term.present` in a loop matching `prismtui.zig`'s old hand-rolled `runInPlace`: arrows
/// move focus via the shared `enix_term.Decoder`, everything else routes to the `FocusRing`, and
/// Escape returns control to the caller (this dispatcher owns no ulib/syscall knowledge, so restoring
/// the tty + exiting is the app's job, same as it always was). Quit is Escape-ONLY (not also `q`, as
/// prismtui's original hand-rolled loop had it) — a text-input consumer (prismsh-TUI, 01M0TMZ71) needs
/// the letter 'q' to reach its focused control as ordinary text, and this dispatcher's route is shared
/// by every `.terminal`-mode app, so the demo-only shortcut had to go rather than fork the loop per-app.
fn runEnixTerminal(root: *prism.Control, opts: Options) !void {
    const et_opts = opts.enix_terminal orelse return error.MissingEnixTerminal;
    const et = prism.enix_term;
    const focus = if (opts.focus_from) |f| f(root) else opts.focus_items;
    var ring = prism.FocusRing.init(focus);
    var dec = et.Decoder{};
    var force_full = true;

    while (true) {
        if (opts.on_tick) |tick| tick(opts.tick_ctx);
        et.present(et_opts.io, root, et_opts.front, et_opts.back, &force_full);

        const raw = et_opts.io.readByte(et_opts.io.ctx) orelse continue;
        switch (dec.feed(raw)) {
            .key => |k| if (!enixRouteKey(&ring, k, opts.enix_raw_arrows)) return,
            .pending => {
                // Mid-escape: pull the continuation bytes until the decoder yields a key (or resolves a
                // lone Escape on idle) — same read-ahead shape `prismtui.runInPlace` used.
                while (true) {
                    const b = et_opts.io.readByte(et_opts.io.ctx) orelse {
                        if (dec.flush()) |k| if (!enixRouteKey(&ring, k, opts.enix_raw_arrows)) return;
                        break;
                    };
                    switch (dec.feed(b)) {
                        .key => |k| {
                            const keep_going = enixRouteKey(&ring, k, opts.enix_raw_arrows);
                            if (!keep_going) return;
                            break;
                        },
                        .pending => {},
                    }
                }
            },
        }
    }
}

/// Route one decoded key exactly like `prismtui.zig`'s old `routeKey`: arrows move focus, everything
/// else (printables, Tab, Enter/Space) goes to the `FocusRing`. Returns `false` on Escape, telling
/// `runEnixTerminal` to return (the caller quits) — Escape-only (see the module doc comment above
/// `runEnixTerminal`): 'q' now routes to the focused control like any other printable.
///
/// `raw_arrows` (see `Options.enix_raw_arrows`): when true, arrows skip the focus-move default and route
/// to the focused control's `on_key` instead, exactly like any other key — the arrow-key twin of
/// `window.zig`'s own `raw_arrows` opt-out.
fn enixRouteKey(ring: *prism.FocusRing, k: u21, raw_arrows: bool) bool {
    const et = prism.enix_term;
    switch (k) {
        et.Key.esc => return false,
        et.Key.up, et.Key.down, et.Key.left, et.Key.right => {
            if (raw_arrows) {
                _ = ring.handleKey(k);
            } else if (k == et.Key.up or k == et.Key.left) {
                ring.move(-1);
            } else {
                ring.move(1);
            }
        },
        else => if (k < 0x100) {
            _ = ring.handleKey(@intCast(k));
        },
    }
    return true;
}

/// Parse `--mode <x>` / `--mode=<x>` from the process args, ignoring everything else. Returns null when no
/// `--mode` is present (⇒ the caller's default applies). No args library: a hand walk so the dispatcher
/// stays dependency-light and the same shape can later run on a thin Enix arg vector.
fn modeFromArgs(alloc: std.mem.Allocator, args: std.process.Args) !?Mode {
    var it = try args.iterateAllocator(alloc);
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
fn runWindow(alloc: std.mem.Allocator, root: *prism.Control, opts: Options) !void {
    // The PIXEL sink (M1-A): rasterize through the prism PixelSurface backend — the same present path the
    // Enix `window` arm drives (Control tree → cell render → CellAdapter → truecolor pixel buffer,
    // theme-resolved). On Enix the resulting pixel buffer is handed to the compositor window backing;
    // here (no compositor) we emit the one-line summary, the buffer host-exercised + test-inspectable.
    if (opts.window_sink == .pixel) {
        var ps_store = try renderToPixelSurface(alloc, root, opts.width, opts.height);
        defer ps_store.deinit(alloc);
        std.debug.print(
            "prism window mode (host PixelSurface render-to-buffer): {d}x{d} cells -> {d}x{d} px ({d} pixels)\n",
            .{ opts.width, opts.height, ps_store.width, ps_store.height, ps_store.pixels.len },
        );
        return;
    }

    var fb_store = try renderToFramebuffer(alloc, root, opts.width, opts.height);
    defer fb_store.deinit(alloc);
    const fb = fb_store.framebuffer();

    // Output goes through `std.debug.print` (stderr) — the repo's example convention (see gallery/
    // projections); a PPM dump is still redirectable (`2>frame.ppm`). On Enix this whole arm is replaced
    // by the real windowed-pixel present (M1) — the framebuffer is handed to the compositor, not printed.
    switch (opts.window_sink) {
        .summary => std.debug.print(
            "prism window mode (host render-to-buffer): {d}x{d} cells -> {d}x{d} px ({d} pixels)\n",
            .{ opts.width, opts.height, fb.width, fb.height, fb.pixels.len },
        ),
        .ppm => writePpm(fb),
        .pixel => unreachable, // handled above
    }
}

/// The reusable host render-to-buffer: lay the tree out on a `width×height` cell Surface, then blit it to
/// a freshly-allocated 32-bit `Framebuffer` with the built-in 8×8 font. Returned owned so a test can
/// inspect the pixels. This is the cell↔framebuffer toggle's framebuffer half, host-exercised.
pub const RenderedFramebuffer = struct {
    pixels: []u32,
    width: u32,
    height: u32,

    pub fn framebuffer(self: *RenderedFramebuffer) prism.framebuffer.Framebuffer {
        return .{ .pixels = self.pixels, .width = self.width, .height = self.height, .pitch = self.width };
    }
    pub fn deinit(self: *RenderedFramebuffer, alloc: std.mem.Allocator) void {
        alloc.free(self.pixels);
    }
};

pub fn renderToFramebuffer(alloc: std.mem.Allocator, root: *prism.Control, w: u16, h: u16) !RenderedFramebuffer {
    var surf = try prism.Surface.init(alloc, w, h);
    defer surf.deinit(alloc);
    var sched = prism.Scheduler.init(root);
    _ = sched.frame(&surf, .{ .x = 0, .y = 0, .w = w, .h = h }); // first frame: tree starts dirty ⇒ paints

    const font = prism.framebuffer.font8x8;
    const px_w: u32 = @as(u32, w) * font.cell_w;
    const px_h: u32 = @as(u32, h) * font.cell_h;
    const pixels = try alloc.alloc(u32, px_w * px_h);
    var rf = RenderedFramebuffer{ .pixels = pixels, .width = px_w, .height = px_h };
    prism.framebuffer.present(&surf, rf.framebuffer(), font, &prism.framebuffer.default_palette);
    return rf;
}

/// The M1-A windowed-PIXEL render-to-buffer: lay the tree out on a cell `Surface`, render it, then
/// rasterize that cell render into a truecolor `PixelSurface` via the `CellAdapter` (theme-resolved
/// colors, the `FontMetrics` glyphDraw hook — font8x8 today, a TTF atlas drops in without touching this).
/// This is the SAME path the Enix `window` arm drives (prismdemo's DualMode present): the pixel buffer is the
/// convergence point for the TTF atlas + the TitleBar chrome. Returned owned so a test can inspect pixels.
pub const RenderedPixelSurface = struct {
    pixels: []u32,
    width: u32,
    height: u32,

    pub fn deinit(self: *RenderedPixelSurface, alloc: std.mem.Allocator) void {
        alloc.free(self.pixels);
    }
};

pub fn renderToPixelSurface(alloc: std.mem.Allocator, root: *prism.Control, w: u16, h: u16) !RenderedPixelSurface {
    // Lay out + render on a cell Surface (cell coordinates — the CellAdapter's coordinate contract).
    var surf = try prism.Surface.init(alloc, w, h);
    defer surf.deinit(alloc);
    var sched = prism.Scheduler.init(root);
    _ = sched.frame(&surf, .{ .x = 0, .y = 0, .w = w, .h = h }); // first frame: tree starts dirty ⇒ paints

    // The pixel surface tiles the cell grid at the font's cell size (8×8): w*8 × h*8 pixels.
    const psx = prism.pixel_surface;
    const font = psx.font8x8;
    const px_w: u32 = @as(u32, w) * font.cell_w;
    const px_h: u32 = @as(u32, h) * font.cell_h;
    const pixels = try alloc.alloc(u32, px_w * px_h);
    @memset(pixels, 0);
    var ps = psx.PixelSurface{
        .pixels = pixels,
        .width = px_w,
        .height = px_h,
        .pitch = px_w,
        .theme = &psx.default_pixel_theme,
        .metrics = psx.font8x8_metrics,
    };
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
fn runNative(root: *prism.Control, opts: Options) !void {
    if (builtin.os.tag != .windows) {
        std.debug.print("prism: `native` mode is Windows-only (build for a -windows target)\n", .{});
        return error.Unsupported;
    }
    var w = try win32.Window.open(opts.title, @as(i32, opts.width) * 8, @as(i32, opts.height) * 16);
    try w.present(root);
    const focus = if (opts.focus_from) |f| f(root) else opts.focus_items;
    var ring = prism.FocusRing.init(focus);
    if (focus.len > 0) w.setFocusRing(&ring);
    w.on_tick = opts.on_tick;
    w.tick_ctx = opts.tick_ctx;
    w.startSync();
    w.pumpUntilClosed();
    w.deinit();
}

/// `semantic` mode: render the cap-gated agent projection of the tree to stdout. The agent face is the
/// same tree, read by verb under a cap-set — no scraping. Rides alongside any render mode in a real app
/// (over a channel); offered standalone here for a headless agent harness.
fn runSemantic(root: *prism.Control, opts: Options) !void {
    var sink = prism.SemanticText{};
    // A standalone headless run has no window manager — it IS the focus owner (focus-model.md
    // "A tree with no window is host_focused = true").
    prism.semanticView(root, .{ .caps = opts.caps, .host_focused = true }, &sink);
    std.debug.print("{s}", .{sink.slice()});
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

test "renderToFramebuffer: cell render rasterizes into a non-blank pixel buffer" {
    const root = try buildSmallTree(testing.allocator);
    defer destroySmallTree(testing.allocator, root);
    var rf = try renderToFramebuffer(testing.allocator, root, 10, 3);
    defer rf.deinit(testing.allocator);
    // 10×3 cells × 8×8 font = 80×24 px.
    try testing.expectEqual(@as(u32, 80), rf.width);
    try testing.expectEqual(@as(u32, 24), rf.height);
    try testing.expectEqual(@as(usize, 80 * 24), rf.pixels.len);
    // The border draws box-drawing glyphs ⇒ at least one foreground pixel differs from the bg corner.
    const bg = prism.framebuffer.default_palette[prism.framebuffer.paletteIndex(.default, true)];
    var any_fg = false;
    for (rf.pixels) |p| {
        if (p != bg) {
            any_fg = true;
            break;
        }
    }
    try testing.expect(any_fg);
}

test "renderToPixelSurface: cell render rasterizes into a truecolor pixel buffer (M1-A)" {
    const root = try buildSmallTree(testing.allocator);
    defer destroySmallTree(testing.allocator, root);
    prism.glyphs.force(.unicode);
    defer prism.glyphs.mode = .auto;
    var ps = try renderToPixelSurface(testing.allocator, root, 10, 3);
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

test "semantic mode projects the tree under a cap-set (smoke)" {
    const root = try buildSmallTree(testing.allocator);
    defer destroySmallTree(testing.allocator, root);
    var sink = prism.SemanticText{};
    prism.semanticView(root, .{ .host_focused = true }, &sink);
    try testing.expect(sink.slice().len > 0);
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
    const px_w: u32 = @as(u32, W) * font.cell_w; // 20 * 8 = 160
    const px_h: u32 = @as(u32, H) * font.cell_h; //  6 * 8 = 48
    const pixels = try testing.allocator.alloc(u32, px_w * px_h);
    defer testing.allocator.free(pixels);
    @memset(pixels, 0);

    const fb = prism.framebuffer.Framebuffer{ .pixels = pixels, .width = px_w, .height = px_h, .pitch = px_w };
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
    const px_w: u32 = @as(u32, W) * font.cell_w;
    const px_h: u32 = @as(u32, H) * font.cell_h;
    const pixels = try testing.allocator.alloc(u32, px_w * px_h);
    defer testing.allocator.free(pixels);
    @memset(pixels, 0);
    const fb = prism.framebuffer.Framebuffer{ .pixels = pixels, .width = px_w, .height = px_h, .pitch = px_w };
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
