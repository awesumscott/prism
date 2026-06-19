//! Hosted-terminal backend dispatcher + the shared interactive loop. `Terminal` is comptime-selected by
//! target OS — POSIX (Linux/macOS/BSD) or Windows — and exposes one small surface (`init`/`deinit`/
//! `querySize`/`readByte`/`present` + `w`/`h`). `runLive` is platform-agnostic: it only touches that
//! surface + the (pure) library, so the demo runs unchanged on every terminal. (Enix is NOT here — it's
//! a display-server/VGA backend, see `enix.zig`.)
//!
//! The demo is built as a View over a view-model (the pattern in `../docs/views.md`): `DashboardVM`
//! holds the data + commands, `DashboardView` owns the control subtree + a stored `*VM` and routes
//! commands back to it via `@fieldParentPtr` — so there are NO file-scope globals.

const std = @import("std");
const builtin = @import("builtin");
const prism = @import("prism");

pub const Terminal = switch (builtin.os.tag) {
    .windows => @import("term_windows.zig").Terminal,
    else => @import("term_posix.zig").Terminal, // linux, macos, *bsd
};

// ── the view-model: the data + commands the View binds to / drives ─────────────────────────────────
const DashboardVM = struct {
    count: i32 = 0,
    count_text: prism.Signal([]const u8),
    wrap_text: prism.Signal([]const u8),
    // double-buffer the counter text: `Signal([]const u8)` compares by CONTENT, so the previous value's
    // bytes must survive the compare (the same reason the old g_count_buf existed — now it lives here).
    buf: [2][32]u8 = undefined,
    bi: u1 = 0,

    fn init() DashboardVM {
        return .{
            .count_text = prism.Signal([]const u8).init("counter: 0"),
            .wrap_text = prism.Signal([]const u8).init("wrap: off"),
        };
    }
    fn refresh(self: *DashboardVM) void {
        const t = std.fmt.bufPrint(&self.buf[self.bi], "counter: {d}", .{self.count}) catch "counter";
        self.count_text.set(t);
        self.bi ^= 1;
    }
    pub fn increment(self: *DashboardVM) void {
        self.count += 1;
        self.refresh();
    }
    pub fn decrement(self: *DashboardVM) void {
        self.count -= 1;
        self.refresh();
    }
    pub fn reset(self: *DashboardVM) void {
        self.count = 0;
        self.refresh();
    }
    pub fn setWrap(self: *DashboardVM, on: bool) void {
        self.wrap_text.set(if (on) "wrap: on" else "wrap: off"); // distinct literals ⇒ no double-buffer
    }
};

// ── the View: owns its control subtree + a stored *VM; commands recover it via @fieldParentPtr ──────
// Grid track defs + placement are comptime-constant (no self-pointers) ⇒ module statics.
const cols = [_]prism.Track{ .{ .fixed = 16 }, .{ .star = 1 } };
const rows = [_]prism.Track{ .auto, .auto, .auto, .auto };
const place = [_]prism.GridPos{
    .{ .row = 0, .col = 0 }, .{ .row = 0, .col = 1 },
    .{ .row = 1, .col = 0 }, .{ .row = 1, .col = 1 },
    .{ .row = 2, .col = 0 }, .{ .row = 2, .col = 1 },
    .{ .row = 3, .col = 0 }, .{ .row = 3, .col = 1 },
};

const DashboardView = struct {
    vm: *DashboardVM,
    // controls (stable addresses — the View is wired once, in place, and never moved)
    title: prism.TextBlock,
    blank: prism.TextBlock,
    btn_inc: prism.Button,
    btn_dec: prism.Button,
    btn_reset: prism.Button,
    cb_wrap: prism.Checkbox,
    v_count: prism.TextBlock,
    v_uni: prism.TextBlock,
    v_wrap: prism.TextBlock,
    v_hint: prism.TextBlock,
    grid: prism.Grid,
    stack: prism.StackPanel,
    border: prism.Border,
    // child-pointer arrays referencing the controls above ⇒ View fields (they point into `self`)
    grid_kids: [8]*prism.Control,
    stack_kids: [3]*prism.Control,
    focus_items: [4]*prism.Control,

    fn init(self: *DashboardView, vm: *DashboardVM) void {
        self.vm = vm;
        self.title = prism.TextBlock.init("the enix annex · prism — live");
        self.title.fg = .green;
        self.blank = prism.TextBlock.init("");
        // column 0 = focusable controls; the chrome scales with the glyph tier / layout context.
        self.btn_inc = prism.Button.init("Increment", &.{.{ .verb = .invoke, .handler = onInc }});
        self.btn_dec = prism.Button.init("Decrement", &.{.{ .verb = .invoke, .handler = onDec }});
        self.btn_reset = prism.Button.init("Reset", &.{.{ .verb = .invoke, .handler = onReset }});
        self.cb_wrap = prism.Checkbox.init("Wrap text", false);
        self.cb_wrap.on_change = onWrap; // Checkbox commands ride on_change, not the action path
        // column 1 = a bound value / sample text / the key hint
        self.v_count = prism.TextBlock.init("");
        self.v_count.bindText(&vm.count_text);
        self.v_count.fg = .cyan;
        self.v_uni = prism.TextBlock.init("日本 café ☕ 😀 🇺🇸");
        self.v_wrap = prism.TextBlock.init("");
        self.v_wrap.bindText(&vm.wrap_text);
        self.v_wrap.fg = .cyan;
        self.v_hint = prism.TextBlock.init("Tab/arrows: move · Enter/Space: activate · q/Esc: quit");
        // build the tree from the controls (assign every control field BEFORE referencing it here)
        self.grid_kids = .{
            &self.btn_inc.control,   &self.v_count.control,
            &self.btn_dec.control,   &self.v_uni.control,
            &self.cb_wrap.control,   &self.v_wrap.control,
            &self.btn_reset.control, &self.v_hint.control,
        };
        self.grid = prism.Grid.init(&cols, &rows, &self.grid_kids, &place);
        self.stack_kids = .{ &self.title.control, &self.blank.control, &self.grid.control };
        self.stack = prism.StackPanel.init(&self.stack_kids);
        self.border = prism.Border.init(&self.stack.control);
        self.border.fg = .blue;
        // hand each interactive control its owner (the View) so its callback reaches the VM via ctx
        self.btn_inc.control.ctx = self;
        self.btn_dec.control.ctx = self;
        self.btn_reset.control.ctx = self;
        self.cb_wrap.control.ctx = self;
        // explicit tab order, matching the visual top-to-bottom layout
        self.focus_items = .{ &self.btn_inc.control, &self.btn_dec.control, &self.cb_wrap.control, &self.btn_reset.control };
    }
    fn root(self: *DashboardView) *prism.Control {
        return &self.border.control;
    }

    // commands: each control carries `ctx = self` (set at wire time), so the handler reaches the View
    // directly — no position-coupled @fieldParentPtr, works regardless of nesting.
    fn onInc(_: *prism.Control, ctx: ?*anyopaque) void {
        view(ctx).vm.increment();
    }
    fn onDec(_: *prism.Control, ctx: ?*anyopaque) void {
        view(ctx).vm.decrement();
    }
    fn onReset(_: *prism.Control, ctx: ?*anyopaque) void {
        view(ctx).vm.reset();
    }
    fn onWrap(_: *prism.Control, on: bool, ctx: ?*anyopaque) void {
        view(ctx).vm.setWrap(on);
    }
    inline fn view(ctx: ?*anyopaque) *DashboardView {
        return @ptrCast(@alignCast(ctx.?));
    }
};

/// The interactive showcase: a `DashboardView` over a `DashboardVM`. Tab/arrows cycle focus (the focused
/// control highlights); Enter/Space activates it, whose handler calls a VM command, which writes a bound
/// signal — so you watch reactivity + focus + the minimal diff over a real terminal. The dirty-flag
/// `Scheduler` means an idle tick paints nothing. Re-sized each frame. `q`/Esc/Ctrl-C quits.
pub fn runLive() !void {
    const alloc = std.heap.page_allocator;
    var term = try Terminal.init();
    defer term.deinit();

    var vm = DashboardVM.init(); // VM outlives the View (declared first ⇒ dropped last)
    var view: DashboardView = undefined;
    view.init(&vm);
    var ring = prism.FocusRing.init(&view.focus_items);

    var front = try prism.Surface.init(alloc, term.w, term.h);
    var back = try prism.Surface.init(alloc, term.w, term.h);
    defer front.deinit(alloc);
    defer back.deinit(alloc);
    var force_full = true;
    var sched = prism.Scheduler.init(view.root());
    // The last size we laid out for — compare against THIS so a change is caught no matter where it was
    // applied (the POSIX poll at the top, or a Windows resize record in readByte at the bottom).
    var last_w = term.w;
    var last_h = term.h;

    while (true) {
        term.querySize();
        if (term.w != last_w or term.h != last_h) {
            front.deinit(alloc);
            back.deinit(alloc);
            front = try prism.Surface.init(alloc, term.w, term.h);
            back = try prism.Surface.init(alloc, term.w, term.h);
            last_w = term.w;
            last_h = term.h;
            sched.invalidateAll(); // resize ⇒ full relayout next frame
            force_full = true;
        }

        // The scheduler renders into `back` only if something's dirty; an idle tick paints nothing and
        // we skip the diff + present entirely (no per-tick relayout when the UI is quiescent).
        if (sched.frame(&back, .{ .x = 0, .y = 0, .w = term.w, .h = term.h }) or force_full) {
            if (force_full) {
                term.present("\x1b[2J");
                @memset(front.cells, .{}); // diff against a blank front ⇒ everything repaints
                force_full = false;
            }
            var delta = prism.AnsiBuf{};
            prism.diffToAnsi(&front, &back, &delta);
            term.present(delta.slice());

            const tmp = front; // swap (the just-presented frame becomes the new baseline)
            front = back;
            back = tmp;
        }

        if (term.readByte()) |k| {
            if (k == 'q' or k == 3) break; // q / Ctrl-C
            if (k == 27) {
                // ESC is ambiguous: a lone press is Escape (quit), but arrow/function keys arrive as a
                // VT sequence `ESC [ <params> <final>` (or `ESC O <final>`). Read the follow-on: nothing
                // ⇒ a real Escape; otherwise consume the whole sequence so its bytes never leak to the
                // screen, and map the arrows to focus movement.
                const k2 = term.readByte() orelse break; // no continuation ⇒ lone Escape ⇒ quit
                if (k2 == '[' or k2 == 'O') {
                    var fin = term.readByte() orelse 0;
                    while (fin >= 0x30 and fin <= 0x3F) fin = term.readByte() orelse 0; // skip params (e.g. 1;5)
                    switch (fin) {
                        'A', 'D' => ring.move(-1), // Up / Left ⇒ previous control
                        'B', 'C' => ring.move(1), //  Down / Right ⇒ next control
                        else => {}, // Home/End/F-keys/… ignored for now (but consumed, not leaked)
                    }
                }
                // ESC + a non-CSI byte (e.g. an Alt-combo) is consumed and ignored — neither quits nor leaks.
            } else {
                // Tab cycles focus; Enter/Space activate the focused control's cap-checked action. A
                // consumed key invalidated something (focus move or the bound signal) ⇒ next frame paints.
                _ = ring.handleKey(k);
            }
        }
    }
}
