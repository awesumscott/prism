//! Example: the interactive dashboard — a `DashboardView` over a `DashboardVM` (the Views/MVVM pattern
//! in `../docs/views.md`). Tab/arrows cycle focus, Enter/Space activates the focused control, whose
//! handler calls a VM command that writes a bound `Signal` — so you watch reactivity + focus + the
//! minimal diff over a real terminal. `q`/Esc/Ctrl-C quits. The example builds the tree + focus order;
//! the `prism_terminal` runtime owns the terminal + the frame loop (`zig build run-dashboard`).

const std = @import("std");
const prism = @import("prism");
const terminal = @import("prism_terminal");

// ── the view-model: the data + commands the View binds to / drives ─────────────────────────────────
const DashboardVM = struct {
    count: i32 = 0,
    count_text: prism.Signal([]const u8),
    wrap_text: prism.Signal([]const u8),
    // double-buffer the counter text: `Signal([]const u8)` compares by CONTENT, so the previous value's
    // bytes must survive the compare.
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

// ── the View: owns its control subtree + a stored *VM; commands recover it via the control's ctx ────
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

pub fn main() !void {
    var vm = DashboardVM.init(); // VM outlives the View (declared first ⇒ dropped last)
    var view: DashboardView = undefined;
    view.init(&vm);
    try terminal.run(view.root(), &view.focus_items);
}
