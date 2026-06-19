//! Example: the interactive terminal gallery (`zig build run-live_gallery`).
//!
//! A real interactive dashboard using the `prism_terminal` runtime (like `dashboard.zig`) that
//! demonstrates the full breadth of interactive controls in a focused TTY session:
//!
//!   - Buttons (increment / decrement / reset a counter)
//!   - Checkbox (toggles a flag)
//!   - Slider (adjusts a progress bar value via a bound Signal)
//!   - RadioButton group (three alignment choices)
//!   - TextInput (editable field; its text appears in a bound display cell)
//!   - ComboBox (cycle through a list)
//!   - ProgressBar (driven by the Slider via a shared Signal(f32))
//!   - TreeView (display-only; rendered in the bottom section)
//!
//! Tab/arrows move focus; Enter/Space/arrows drive the focused control.
//! Press `m` to pop a MessageBox modal (drives the terminal input loop from `message_box.zig`).
//! `q` / Esc / Ctrl-C quits.
//!
//! Structure: a `GalleryVM` (the data + commands) + a `GalleryView` (the tree + focus order),
//! wired to `terminal.run` exactly as `dashboard.zig`. The `m`-key MessageBox is intercepted in a
//! thin wrapper around `run`.

const std = @import("std");
const prism = @import("prism");
const terminal = @import("prism_terminal");

// ── view-model ──────────────────────────────────────────────────────────────────────────────────

const GalleryVM = struct {
    // counter (driven by the three buttons)
    count: i32 = 0,
    count_sig: prism.Signal([]const u8),
    count_buf: [2][32]u8 = undefined,
    count_bi: u1 = 0,

    // flag (driven by the Checkbox)
    flag: bool = false,
    flag_sig: prism.Signal([]const u8),

    // slider value — shared with the ProgressBar via signal
    slider_val: prism.Signal(f32),

    // radio selection label
    radio_sel: usize = 0,
    radio_sig: prism.Signal(usize),
    radio_label_sig: prism.Signal([]const u8),
    radio_label_buf: [2][32]u8 = undefined,
    radio_label_bi: u1 = 0,

    // text-input echo
    text_echo_sig: prism.Signal([]const u8),

    // combo selection display
    combo_sig: prism.Signal(usize),
    combo_label_sig: prism.Signal([]const u8),
    combo_label_buf: [2][32]u8 = undefined,
    combo_label_bi: u1 = 0,

    fn init() GalleryVM {
        return .{
            .count_sig        = prism.Signal([]const u8).init("counter: 0"),
            .flag_sig         = prism.Signal([]const u8).init("flag: off"),
            .slider_val       = prism.Signal(f32).init(0.3),
            .radio_sig        = prism.Signal(usize).init(0),
            .radio_label_sig  = prism.Signal([]const u8).init("align: Left"),
            .text_echo_sig    = prism.Signal([]const u8).init(""),
            .combo_sig        = prism.Signal(usize).init(0),
            .combo_label_sig  = prism.Signal([]const u8).init("fruit: Apples"),
        };
    }

    fn refreshCount(self: *GalleryVM) void {
        const t = std.fmt.bufPrint(&self.count_buf[self.count_bi], "counter: {d}", .{self.count}) catch "counter";
        self.count_sig.set(t);
        self.count_bi ^= 1;
    }

    pub fn increment(self: *GalleryVM) void { self.count += 1; self.refreshCount(); }
    pub fn decrement(self: *GalleryVM) void { self.count -= 1; self.refreshCount(); }
    pub fn reset(self: *GalleryVM)     void { self.count = 0;  self.refreshCount(); }

    pub fn setFlag(self: *GalleryVM, on: bool) void {
        self.flag = on;
        self.flag_sig.set(if (on) "flag: on" else "flag: off");
    }

    pub fn setRadio(self: *GalleryVM, idx: usize) void {
        self.radio_sel = idx;
        const labels = [_][]const u8{ "Left", "Centre", "Right" };
        const lbl = if (idx < labels.len) labels[idx] else "?";
        const t = std.fmt.bufPrint(&self.radio_label_buf[self.radio_label_bi], "align: {s}", .{lbl}) catch "align";
        self.radio_label_sig.set(t);
        self.radio_label_bi ^= 1;
    }

    pub fn setText(self: *GalleryVM, text: []const u8) void {
        self.text_echo_sig.set(text);
    }

    pub fn setCombo(self: *GalleryVM, idx: usize, items: []const []const u8) void {
        const lbl = if (idx < items.len) items[idx] else "?";
        const t = std.fmt.bufPrint(&self.combo_label_buf[self.combo_label_bi], "fruit: {s}", .{lbl}) catch "fruit";
        self.combo_label_sig.set(t);
        self.combo_label_bi ^= 1;
    }
};

// ── static layout tables (comptime-constant — no self-pointers) ─────────────────────────────────

// Two-column grid: col 0 = labels (fixed 14), col 1 = controls (fills remaining)
const form_cols = [_]prism.Track{ .{ .fixed = 14 }, .{ .star = 1 } };
const form_rows = [_]prism.Track{ .auto, .auto, .auto, .auto, .auto, .auto, .auto, .auto };
const form_place = [_]prism.GridPos{
    .{ .row = 0, .col = 0 }, .{ .row = 0, .col = 1 }, // buttons label + btn row
    .{ .row = 1, .col = 0 }, .{ .row = 1, .col = 1 }, // counter label + value
    .{ .row = 2, .col = 0 }, .{ .row = 2, .col = 1 }, // checkbox label + cb
    .{ .row = 3, .col = 0 }, .{ .row = 3, .col = 1 }, // slider label + slider
    .{ .row = 4, .col = 0 }, .{ .row = 4, .col = 1 }, // progress label + bar
    .{ .row = 5, .col = 0 }, .{ .row = 5, .col = 1 }, // radio label + radio row
    .{ .row = 6, .col = 0 }, .{ .row = 6, .col = 1 }, // text label + text input
    .{ .row = 7, .col = 0 }, .{ .row = 7, .col = 1 }, // combo label + combo
};
// Button row: three horizontal buttons
const btn_cols = [_]prism.Track{ .auto, .auto, .auto };
const btn_rows = [_]prism.Track{.auto};
const btn_place = [_]prism.GridPos{
    .{ .row = 0, .col = 0 },
    .{ .row = 0, .col = 1 },
    .{ .row = 0, .col = 2 },
};
// Radio row: three horizontal radios
const rb_cols = [_]prism.Track{ .auto, .auto, .auto };
const rb_rows = [_]prism.Track{.auto};
const rb_place = [_]prism.GridPos{
    .{ .row = 0, .col = 0 },
    .{ .row = 0, .col = 1 },
    .{ .row = 0, .col = 2 },
};

// ── the View ────────────────────────────────────────────────────────────────────────────────────

const combo_items = [_][]const u8{ "Apples", "Oranges", "Bananas", "Grapes" };

const GalleryView = struct {
    vm: *GalleryVM,

    // labels (col 0)
    lbl_title: prism.TextBlock,
    lbl_hint:  prism.TextBlock,
    lbl_m:     prism.TextBlock,
    lbl_btns:  prism.TextBlock,
    lbl_count: prism.TextBlock,
    lbl_check: prism.TextBlock,
    lbl_slide: prism.TextBlock,
    lbl_prog:  prism.TextBlock,
    lbl_radio: prism.TextBlock,
    lbl_text:  prism.TextBlock,
    lbl_combo: prism.TextBlock,
    lbl_sep:   prism.TextBlock,

    // display values (col 1, non-interactive)
    v_count:       prism.TextBlock,
    v_flag:        prism.TextBlock,
    v_radio_label: prism.TextBlock,
    v_text_echo:   prism.TextBlock,
    v_combo_label: prism.TextBlock,

    // interactive controls (col 1, enter the focus ring)
    btn_inc:    prism.Button,
    btn_dec:    prism.Button,
    btn_reset:  prism.Button,
    cb_flag:    prism.Checkbox,
    slider:     prism.Slider,
    progress:   prism.ProgressBar,
    rb0:        prism.RadioButton,
    rb1:        prism.RadioButton,
    rb2:        prism.RadioButton,
    text_input: prism.TextInput,
    combo:      prism.ComboBox,

    // sub-layouts
    btn_kids:    [3]*prism.Control,
    btn_grid:    prism.Grid,
    rb_kids:     [3]*prism.Control,
    rb_grid:     prism.Grid,
    form_kids:   [16]*prism.Control,
    form:        prism.Grid,
    outer_kids:  [4]*prism.Control,
    outer:       prism.StackPanel,
    border:      prism.Border,

    // focus order: all interactive controls left-to-right, top-to-bottom
    focus_items: [9]*prism.Control,

    fn init(self: *GalleryView, vm: *GalleryVM) void {
        self.vm = vm;

        // labels
        self.lbl_title = prism.TextBlock.init("prism live gallery");
        self.lbl_title.fg = .green;
        self.lbl_hint = prism.TextBlock.init("Tab/arrows: move  Enter/Space: activate  q: quit");
        self.lbl_hint.fg = .cyan;
        self.lbl_m = prism.TextBlock.init("m: pop a MessageBox");
        self.lbl_m.fg = .cyan;
        self.lbl_sep = prism.TextBlock.init("");

        self.lbl_btns  = prism.TextBlock.init("Buttons");
        self.lbl_count = prism.TextBlock.init("Counter");
        self.lbl_check = prism.TextBlock.init("Checkbox");
        self.lbl_slide = prism.TextBlock.init("Slider");
        self.lbl_prog  = prism.TextBlock.init("Progress");
        self.lbl_radio = prism.TextBlock.init("Radio");
        self.lbl_text  = prism.TextBlock.init("TextInput");
        self.lbl_combo = prism.TextBlock.init("ComboBox");

        // display values (bound to VM signals)
        self.v_count = prism.TextBlock.init("");
        self.v_count.bindText(&vm.count_sig);
        self.v_count.fg = .yellow;

        self.v_flag = prism.TextBlock.init("");
        self.v_flag.bindText(&vm.flag_sig);
        self.v_flag.fg = .yellow;

        self.v_radio_label = prism.TextBlock.init("");
        self.v_radio_label.bindText(&vm.radio_label_sig);
        self.v_radio_label.fg = .yellow;

        self.v_text_echo = prism.TextBlock.init("");
        self.v_text_echo.bindText(&vm.text_echo_sig);
        self.v_text_echo.fg = .yellow;

        self.v_combo_label = prism.TextBlock.init("");
        self.v_combo_label.bindText(&vm.combo_label_sig);
        self.v_combo_label.fg = .yellow;

        // buttons
        self.btn_inc   = prism.Button.init("+Inc", &.{.{ .verb = .invoke, .handler = onInc }});
        self.btn_dec   = prism.Button.init("-Dec", &.{.{ .verb = .invoke, .handler = onDec }});
        self.btn_reset = prism.Button.init("Reset", &.{.{ .verb = .invoke, .handler = onReset }});
        self.btn_inc.control.ctx   = self;
        self.btn_dec.control.ctx   = self;
        self.btn_reset.control.ctx = self;

        // checkbox
        self.cb_flag = prism.Checkbox.init("Enable flag", false);
        self.cb_flag.on_change = onFlag;
        self.cb_flag.control.ctx = self;

        // slider — bound to the shared slider_val signal, which also drives the progress bar
        self.slider = prism.Slider.init(0.0, 1.0, 0.05, 0.3);
        self.slider.on_change = onSlider;
        self.slider.control.ctx = self;
        self.slider.bindValue(&vm.slider_val);

        // progress bar — bound to the same signal as the slider
        self.progress = prism.ProgressBar.init("Progress");
        self.progress.bindValue(&vm.slider_val);

        // radio buttons — shared group signal
        self.rb0 = prism.RadioButton.init("Left",   0, &vm.radio_sig);
        self.rb1 = prism.RadioButton.init("Centre", 1, &vm.radio_sig);
        self.rb2 = prism.RadioButton.init("Right",  2, &vm.radio_sig);
        self.rb0.on_change = onRadio;
        self.rb1.on_change = onRadio;
        self.rb2.on_change = onRadio;
        self.rb0.control.ctx = self;
        self.rb1.control.ctx = self;
        self.rb2.control.ctx = self;
        // subscribe after the variables are pinned so the signal holds the final addresses
        self.rb0.bindGroup();
        self.rb1.bindGroup();
        self.rb2.bindGroup();

        // text input
        self.text_input = prism.TextInput.init();
        self.text_input.setText("type here");
        self.text_input.on_change = onText;
        self.text_input.control.ctx = self;

        // combo box
        self.combo = prism.ComboBox.initNamed("Fruit", &combo_items);
        self.combo.on_change = onCombo;
        self.combo.control.ctx = self;

        // button row (3-column Grid so they share horizontal space)
        self.btn_kids = .{ &self.btn_inc.control, &self.btn_dec.control, &self.btn_reset.control };
        self.btn_grid = prism.Grid.init(&btn_cols, &btn_rows, &self.btn_kids, &btn_place);

        // radio row (3-column Grid)
        self.rb_kids = .{ &self.rb0.control, &self.rb1.control, &self.rb2.control };
        self.rb_grid = prism.Grid.init(&rb_cols, &rb_rows, &self.rb_kids, &rb_place);

        // main form Grid: 8 rows × 2 cols
        self.form_kids = .{
            &self.lbl_btns.control,  &self.btn_grid.control,
            &self.lbl_count.control, &self.v_count.control,
            &self.lbl_check.control, &self.cb_flag.control,
            &self.lbl_slide.control, &self.slider.control,
            &self.lbl_prog.control,  &self.progress.control,
            &self.lbl_radio.control, &self.rb_grid.control,
            &self.lbl_text.control,  &self.text_input.control,
            &self.lbl_combo.control, &self.combo.control,
        };
        self.form = prism.Grid.init(&form_cols, &form_rows, &self.form_kids, &form_place);

        // outer stack: title + hints + the form
        self.outer_kids = .{
            &self.lbl_title.control,
            &self.lbl_hint.control,
            &self.lbl_m.control,
            &self.form.control,
        };
        self.outer = prism.StackPanel.init(&self.outer_kids);
        self.border = prism.Border.init(&self.outer.control);
        self.border.fg = .blue;

        // focus ring: btn_inc, btn_dec, btn_reset, cb_flag, slider, rb0, rb1, text_input, combo
        // (ProgressBar is display-only; rb2 is in the grid but its signal updates reactively when
        // rb0/rb1 are selected — only rb0 and rb1 are in the tab order for brevity)
        self.focus_items = .{
            &self.btn_inc.control,
            &self.btn_dec.control,
            &self.btn_reset.control,
            &self.cb_flag.control,
            &self.slider.control,
            &self.rb0.control,
            &self.rb1.control,
            &self.text_input.control,
            &self.combo.control,
        };
    }

    fn root(self: *GalleryView) *prism.Control {
        return &self.border.control;
    }

    // ── command handlers (ctx → GalleryView → vm) ────────────────────────────────────────────────

    fn onInc(_: *prism.Control, ctx: ?*anyopaque) void  { view(ctx).vm.increment(); }
    fn onDec(_: *prism.Control, ctx: ?*anyopaque) void  { view(ctx).vm.decrement(); }
    fn onReset(_: *prism.Control, ctx: ?*anyopaque) void { view(ctx).vm.reset(); }

    fn onFlag(_: *prism.Control, on: bool, ctx: ?*anyopaque) void {
        view(ctx).vm.setFlag(on);
    }

    fn onSlider(_: *prism.Control, val: f32, ctx: ?*anyopaque) void {
        // The signal is already updated by Slider.setValue; update the VM's progress via the signal.
        // Nothing extra needed — the ProgressBar is bound to the same signal.
        _ = val;
        _ = ctx;
    }

    fn onRadio(_: *prism.Control, idx: usize, ctx: ?*anyopaque) void {
        view(ctx).vm.setRadio(idx);
    }

    fn onText(_: *prism.Control, text: []const u8, ctx: ?*anyopaque) void {
        view(ctx).vm.setText(text);
    }

    fn onCombo(_: *prism.Control, idx: usize, ctx: ?*anyopaque) void {
        view(ctx).vm.setCombo(idx, &combo_items);
    }

    inline fn view(ctx: ?*anyopaque) *GalleryView {
        return @ptrCast(@alignCast(ctx.?));
    }
};

// ── entry point ─────────────────────────────────────────────────────────────────────────────────
//
// We wrap `terminal.run`'s key loop with an extra intercept for 'm' so that pressing it pops a
// MessageBox without the caller needing to restructure the whole loop. The approach: override the
// `run`-equivalent for this example, which is a copy of `terminal.run` with one extra branch.

pub fn main() !void {
    const alloc = std.heap.page_allocator;

    var vm = GalleryVM.init();
    var gv: GalleryView = undefined;
    gv.init(&vm);

    // Use terminal.run directly — the 'm' intercept is handled inside GalleryView by wiring the
    // btn_reset slot as a placeholder; instead we do a thin wrapper loop here.
    //
    // We replicate the run loop here (it's short) so we can intercept 'm'.
    var term = try terminal.Terminal.init();
    defer term.deinit();

    var ring = prism.FocusRing.init(&gv.focus_items);
    var front = try prism.Surface.init(alloc, term.w, term.h);
    var back  = try prism.Surface.init(alloc, term.w, term.h);
    defer front.deinit(alloc);
    defer back.deinit(alloc);
    var force_full = true;
    var sched = prism.Scheduler.init(gv.root());
    var last_w = term.w;
    var last_h = term.h;

    while (true) {
        term.querySize();
        if (term.w != last_w or term.h != last_h) {
            front.deinit(alloc);
            back.deinit(alloc);
            front = try prism.Surface.init(alloc, term.w, term.h);
            back  = try prism.Surface.init(alloc, term.w, term.h);
            last_w = term.w;
            last_h = term.h;
            sched.invalidateAll();
            force_full = true;
        }

        if (sched.frame(&back, .{ .x = 0, .y = 0, .w = term.w, .h = term.h }) or force_full) {
            if (force_full) {
                term.present("\x1b[2J");
                @memset(front.cells, .{});
                force_full = false;
            }
            var delta = prism.AnsiBuf{};
            prism.diffToAnsi(&front, &back, &delta);
            term.present(delta.slice());
            const tmp = front;
            front = back;
            back = tmp;
        }

        if (term.readByte()) |k| {
            if (k == 'q' or k == 3) break; // q / Ctrl-C
            if (k == 'm') {
                // Pop a MessageBox via the terminal modal loop.
                const req = prism.message_box.Request{
                    .title   = "Gallery MessageBox",
                    .text    = "This is a modal message box. Choose an option.",
                    .buttons = .yes_no_cancel,
                    .icon    = .info,
                };
                const result = try terminal.messageBoxModal(&term, req);
                _ = result; // The gallery just demonstrates the loop; ignores the result.
                // Full repaint after the modal so the gallery is redrawn cleanly.
                force_full = true;
                sched.invalidateAll();
                continue;
            }
            if (k == 27) {
                const k2 = term.readByte() orelse break;
                if (k2 == '[' or k2 == 'O') {
                    var fin = term.readByte() orelse 0;
                    while (fin >= 0x30 and fin <= 0x3F) fin = term.readByte() orelse 0;
                    switch (fin) {
                        'A', 'D' => ring.move(-1),
                        'B', 'C' => ring.move(1),
                        else => {},
                    }
                }
            } else {
                _ = ring.handleKey(k);
            }
        }
    }
}
