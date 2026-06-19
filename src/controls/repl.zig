//! `Repl` — a generic command/eval pane built on `Console`.
//!
//! **Wraps**: a `ConsoleTyped` ring for display; adds command HISTORY (up/down arrow recall through
//! prior submitted lines, fixed-capacity FIFO ring) and an optional completion hook.
//!
//! **History**: up to `hist_cap` submitted command strings are remembered, each up to `hist_line_cap`
//! bytes.  Up arrow navigates older entries; Down arrow returns towards the live edit buffer.  The
//! live buffer is preserved when navigating (restored on Down past the newest entry).
//!
//! **Completion**: an optional `on_complete` callback receives the current input prefix and may return
//! a suffix to append.  Bound to Tab (which `Console` normally passes through to FocusRing; `Repl`
//! intercepts it here and does NOT forward to FocusRing when a completion fires).
//!
//! **Submit echo**: when the user submits a command, the REPL echoes it to the scrollback as
//! `<prompt><command>`, then invokes `on_eval`; the returned slice (if any) is appended to the
//! scrollback as a separate line.
//!
//! **No duplicated logic**: the scrollback ring, input line, and scroll behaviour all live in
//! `Console`.  `Repl` only adds the history ring and the eval/echo dispatch.
//!
//! **Semantic face**: `role = .region`, focusable; no native widget.

const std = @import("std");
const core = @import("../core/core.zig");
const render = @import("../render/render.zig");
const console_mod = @import("console.zig");
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;

/// A REPL pane wrapping a `ConsoleTyped` ring.
///
/// `max_lines`    — scrollback ring capacity (passed to Console).
/// `line_cap`     — max bytes per output line (passed to Console).
/// `input_cap`    — max bytes in the input field (passed to Console).
/// `hist_cap`     — how many submitted commands to remember (FIFO ring).
/// `hist_line_cap`— max bytes per history entry (clamped silently on overflow).
pub fn ReplTyped(
    comptime max_lines: usize,
    comptime line_cap: usize,
    comptime input_cap: usize,
    comptime hist_cap: usize,
    comptime hist_line_cap: usize,
) type {
    comptime std.debug.assert(max_lines >= 1);
    comptime std.debug.assert(line_cap >= 1);
    comptime std.debug.assert(input_cap >= 1);
    comptime std.debug.assert(hist_cap >= 1);
    comptime std.debug.assert(hist_line_cap >= 1);

    const Inner = console_mod.ConsoleTyped(max_lines, line_cap, input_cap);

    return struct {
        const Self = @This();

        /// The embedded Console — the Repl's `control` is a thin shell; the Console drives all
        /// rendering and input.  The Repl intercepts `on_submit` to inject echo + eval, and
        /// intercepts Up/Down for history before they reach Console's scroll handler.
        console: Inner,

        // ── history ring ─────────────────────────────────────────────────────────────────────────────

        hist: [hist_cap][hist_line_cap]u8 = undefined,
        hist_len: [hist_cap]usize = [_]usize{0} ** hist_cap,
        /// Total entries ever pushed (monotonic).  Live count = min(hist_total, hist_cap).
        hist_total: usize = 0,

        // ── history navigation state ─────────────────────────────────────────────────────────────────

        /// Current position in history: 0 = live buffer, 1 = newest, hist_count = oldest.
        hist_pos: usize = 0,
        /// Saved live input for when the user navigates into history (restored on return).
        saved_input: [input_cap]u8 = undefined,
        saved_input_len: usize = 0,

        // ── callbacks ────────────────────────────────────────────────────────────────────────────────

        /// Called on each submitted command; may return a result slice to append to the scrollback.
        /// `null` return (or returning an empty slice) means no output.
        on_eval: ?*const fn (*Control, cmd: []const u8, ctx: ?*anyopaque) ?[]const u8 = null,

        /// Optional completion hook: given the current input prefix, return a suffix to append
        /// (or null / empty to do nothing).  Bound to Tab.
        on_complete: ?*const fn (prefix: []const u8) ?[]const u8 = null,

        // ── vtable for the outer Repl control ────────────────────────────────────────────────────────

        control: Control,

        const vtable = Control.VTable{
            .measure  = measureFn,
            .arrange  = arrangeFn,
            .render   = renderFn,
            .children = childrenFn,
            // widget = null — cell-composite only
        };

        pub fn init() Self {
            var self: Self = .{
                .console = Inner.init(),
                .control = .{
                    .vtable = &vtable,
                    .role   = .region,
                    .on_key = onKey,
                },
            };
            // Wire the console's on_submit back to us so we can echo + eval.
            self.console.on_submit = consoleSubmit;
            return self;
        }

        // ── public API ───────────────────────────────────────────────────────────────────────────────

        /// Write a line to the scrollback (delegates to Console.appendLine).
        pub fn appendLine(self: *Self, text: []const u8) void {
            self.console.appendLine(text);
            self.control.invalidate(.visual);
        }

        /// Append text to the current partial head line (delegates to Console.append).
        pub fn append(self: *Self, text: []const u8) void {
            self.console.append(text);
            self.control.invalidate(.visual);
        }

        /// Number of live (committed) lines visible in the scrollback.
        pub fn lineCount(self: *const Self) usize {
            return self.console.lineCount();
        }

        /// Set the prompt string.
        pub fn setPrompt(self: *Self, p: []const u8) void {
            self.console.prompt = p;
        }

        /// Number of live history entries.
        pub fn histCount(self: *const Self) usize {
            return @min(self.hist_total, hist_cap);
        }

        /// Get history entry `i` counting oldest=0 to newest=histCount()-1.
        pub fn histSlice(self: *const Self, i: usize) []const u8 {
            const count = self.histCount();
            if (i >= count) return "";
            const oldest: usize = if (self.hist_total > hist_cap) self.hist_total - hist_cap else 0;
            const slot = (oldest + i) % hist_cap;
            return self.hist[slot][0..self.hist_len[slot]];
        }

        // ── history internals ────────────────────────────────────────────────────────────────────────

        fn pushHistory(self: *Self, cmd: []const u8) void {
            if (cmd.len == 0) return; // don't store empty commands
            const slot = self.hist_total % hist_cap;
            const n = @min(cmd.len, hist_line_cap);
            @memcpy(self.hist[slot][0..n], cmd[0..n]);
            self.hist_len[slot] = n;
            self.hist_total += 1;
            self.hist_pos = 0; // reset navigation
        }

        /// Navigate into history: pos = 1 is newest, pos = histCount() is oldest.
        fn histNavigate(self: *Self, delta: i32) void {
            const count = self.histCount();
            if (count == 0) return;

            if (self.hist_pos == 0) {
                // Save live input before entering history.
                @memcpy(self.saved_input[0..self.console.input_len], self.console.inputSlice());
                self.saved_input_len = self.console.input_len;
            }

            const new_pos_i: i32 = @as(i32, @intCast(self.hist_pos)) + delta;
            const new_pos: usize = if (new_pos_i <= 0) 0 else @min(@as(usize, @intCast(new_pos_i)), count);

            if (new_pos == 0) {
                // Return to live buffer.
                self.console.input_len   = self.saved_input_len;
                self.console.input_caret = self.saved_input_len;
                @memcpy(self.console.input[0..self.saved_input_len], self.saved_input[0..self.saved_input_len]);
            } else {
                // Load the history entry at new_pos (newest = 1, oldest = histCount).
                const entry_i = count - new_pos; // oldest=0 index in histSlice
                const entry = self.histSlice(entry_i);
                const n = @min(entry.len, input_cap);
                @memcpy(self.console.input[0..n], entry[0..n]);
                self.console.input_len   = n;
                self.console.input_caret = n;
            }
            self.hist_pos = new_pos;
            self.control.invalidate(.visual);
        }

        // ── Console submit callback (static, recovers Repl via @fieldParentPtr) ─────────────────────

        fn consoleSubmit(ctrl: *Control, line: []const u8, ctx: ?*anyopaque) void {
            _ = ctx;
            // Recover the Repl from the Console's control.
            const inner: *Inner = @fieldParentPtr("control", ctrl);
            const self: *Self = @fieldParentPtr("console", inner);

            // Push to history.
            self.pushHistory(line);

            // Echo "<prompt><cmd>" as a single scrollback line.
            // `append` writes to the partial head without committing; then `appendLine("")`
            // commits the head as-is (empty text = no new content, just flushes the partial).
            {
                const prompt = self.console.prompt;
                self.console.append(prompt);
                self.console.append(line);
                self.console.flushLine(); // flush the partial line built above
            }

            // Invoke on_eval; append result if any.
            if (self.on_eval) |eval| {
                if (eval(&self.control, line, self.control.ctx)) |result| {
                    if (result.len > 0) self.console.appendLine(result);
                }
            }

            self.control.invalidate(.visual);
        }

        // ── vtable ───────────────────────────────────────────────────────────────────────────────────

        fn onKey(c: *Control, key: u21) bool {
            const self: *Self = @fieldParentPtr("control", c);
            // Intercept Up/Down for history navigation (before Console sees them as scroll).
            switch (key) {
                0xF002 => { // Up — older history
                    self.histNavigate(1);
                    return true;
                },
                0xF003 => { // Down — newer history (or back to live)
                    self.histNavigate(-1);
                    return true;
                },
                '\t' => { // Tab — completion
                    if (self.on_complete) |complete| {
                        if (complete(self.console.inputSlice())) |suffix| {
                            if (suffix.len > 0) {
                                // Append the suffix to the console's input.
                                var remaining = suffix;
                                while (remaining.len > 0) {
                                    const avail = input_cap -| self.console.input_len;
                                    if (avail == 0) break;
                                    const chunk = @min(remaining.len, avail);
                                    // Insert at end (after current caret — move caret to end first).
                                    self.console.input_caret = self.console.input_len;
                                    const n = @min(chunk, avail);
                                    @memcpy(self.console.input[self.console.input_len..][0..n], remaining[0..n]);
                                    self.console.input_len   += n;
                                    self.console.input_caret += n;
                                    remaining = remaining[chunk..];
                                }
                                self.control.invalidate(.visual);
                                return true; // consumed — do not forward Tab to FocusRing
                            }
                        }
                    }
                    return false; // no completion → forward to FocusRing
                },
                else => {},
            }
            // All other keys: delegate to the Console's handler.
            return self.console.control.on_key.?(&self.console.control, key);
        }

        fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
            const self: *Self = @fieldParentPtr("control", c);
            return self.console.control.measure(avail, ctx);
        }

        fn arrangeFn(c: *Control, final: Rect) void {
            const self: *Self = @fieldParentPtr("control", c);
            self.console.control.arrange(final);
        }

        fn renderFn(c: *const Control, s: *Surface) void {
            const self: *const Self = @fieldParentPtr("control", c);
            // Propagate focus state so the Console renders the caret correctly.
            @constCast(&self.console.control).sem_state.focused = c.sem_state.focused;
            self.console.control.render(s);
        }

        fn childrenFn(c: *const Control) []const *Control {
            _ = c;
            return &.{}; // the Console is embedded — not a separate tree node
        }
    };
}

/// Default Repl: 64 scrollback lines × 256 bytes, 256-byte input, 50 history entries × 256 bytes.
pub const Repl = ReplTyped(64, 256, 256, 50, 256);

// ── tests ──────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

// Convenience type for most tests.
const TestRepl = ReplTyped(16, 64, 64, 8, 64);

test "Repl: init — empty scrollback, no history, no input" {
    var r = TestRepl.init();
    try testing.expectEqual(@as(usize, 0), r.lineCount());
    try testing.expectEqual(@as(usize, 0), r.histCount());
    try testing.expectEqualStrings("", r.console.inputSlice());
}

test "Repl: appendLine writes to scrollback" {
    var r = TestRepl.init();
    r.appendLine("hello");
    try testing.expectEqual(@as(usize, 1), r.lineCount());
}

test "Repl: submit echoes '<prompt><cmd>' and pushes history" {
    var r = TestRepl.init();
    r.console.prompt = "% ";
    // Type "ls" and press Enter
    _ = r.control.on_key.?(&r.control, 'l');
    _ = r.control.on_key.?(&r.control, 's');
    _ = r.control.on_key.?(&r.control, '\r');
    // History has "ls"
    try testing.expectEqual(@as(usize, 1), r.histCount());
    try testing.expectEqualStrings("ls", r.histSlice(0));
    // Scrollback has "% ls"
    var found = false;
    for (0..r.lineCount()) |i| {
        if (std.mem.eql(u8, r.console.lineSlice(i), "% ls")) { found = true; break; }
    }
    try testing.expect(found);
    // Input cleared
    try testing.expectEqualStrings("", r.console.inputSlice());
}

test "Repl: on_eval result is appended to scrollback" {
    const Ctx = struct { called: bool = false };
    var ctx_val = Ctx{};
    const evalFn = struct {
        fn f(ctrl: *Control, cmd: []const u8, ctx: ?*anyopaque) ?[]const u8 {
            _ = ctrl;
            _ = cmd;
            const p: *Ctx = @ptrCast(@alignCast(ctx.?));
            p.called = true;
            return "42";
        }
    }.f;

    var r = TestRepl.init();
    r.control.ctx = &ctx_val;
    r.on_eval = evalFn;
    _ = r.control.on_key.?(&r.control, 'x');
    _ = r.control.on_key.?(&r.control, '\r');
    try testing.expect(ctx_val.called);
    // "42" should be in the scrollback
    var found = false;
    for (0..r.lineCount()) |i| {
        if (std.mem.eql(u8, r.console.lineSlice(i), "42")) { found = true; break; }
    }
    try testing.expect(found);
}

test "Repl: history Up recalls previous commands" {
    var r = TestRepl.init();
    // Submit "aaa" then "bbb"
    inline for ("aaa") |ch| _ = r.control.on_key.?(&r.control, ch);
    _ = r.control.on_key.?(&r.control, '\r');
    inline for ("bbb") |ch| _ = r.control.on_key.?(&r.control, ch);
    _ = r.control.on_key.?(&r.control, '\r');
    try testing.expectEqual(@as(usize, 2), r.histCount());
    // Up once → newest = "bbb"
    _ = r.control.on_key.?(&r.control, 0xF002);
    try testing.expectEqualStrings("bbb", r.console.inputSlice());
    // Up again → older = "aaa"
    _ = r.control.on_key.?(&r.control, 0xF002);
    try testing.expectEqualStrings("aaa", r.console.inputSlice());
}

test "Repl: history Down returns to live buffer" {
    var r = TestRepl.init();
    inline for ("cmd") |ch| _ = r.control.on_key.?(&r.control, ch);
    _ = r.control.on_key.?(&r.control, '\r');
    // Type new input
    inline for ("new") |ch| _ = r.control.on_key.?(&r.control, ch);
    // Up → recall "cmd" (live "new" is saved)
    _ = r.control.on_key.?(&r.control, 0xF002);
    try testing.expectEqualStrings("cmd", r.console.inputSlice());
    // Down → restore "new"
    _ = r.control.on_key.?(&r.control, 0xF003);
    try testing.expectEqualStrings("new", r.console.inputSlice());
}

test "Repl: history ring wraps — oldest overwritten" {
    // hist_cap = 3 for this test
    var r = ReplTyped(8, 32, 32, 3, 32).init();
    inline for (.{ "a", "b", "c", "d" }) |cmd| {
        for (cmd) |ch| _ = r.control.on_key.?(&r.control, ch);
        _ = r.control.on_key.?(&r.control, '\r');
    }
    try testing.expectEqual(@as(usize, 3), r.histCount());
    try testing.expectEqualStrings("b", r.histSlice(0)); // oldest surviving
    try testing.expectEqualStrings("d", r.histSlice(2)); // newest
}

test "Repl: Tab completion appends suffix" {
    const completeFn = struct {
        fn f(prefix: []const u8) ?[]const u8 {
            if (std.mem.startsWith(u8, "hello", prefix)) return "hello"[prefix.len..];
            return null;
        }
    }.f;
    var r = TestRepl.init();
    r.on_complete = completeFn;
    _ = r.control.on_key.?(&r.control, 'h');
    _ = r.control.on_key.?(&r.control, 'e');
    // Tab → should complete to "hello"
    _ = r.control.on_key.?(&r.control, '\t');
    try testing.expectEqualStrings("hello", r.console.inputSlice());
}

test "Repl: Tab with no completion returns false (forward to FocusRing)" {
    var r = TestRepl.init();
    // No on_complete set → Tab is not consumed
    try testing.expect(!r.control.on_key.?(&r.control, '\t'));
}

test "Repl: Escape not consumed (passes to FocusRing)" {
    var r = TestRepl.init();
    try testing.expect(!r.control.on_key.?(&r.control, 0x1B));
}

test "Repl: render delegates to Console (ascii7 mode)" {
    const saved = core.glyphs.mode;
    core.glyphs.force(.ascii7);
    defer core.glyphs.mode = saved;

    var r = TestRepl.init();
    r.console.prompt = "> ";
    r.appendLine("output");
    _ = r.control.on_key.?(&r.control, 'x');

    _ = r.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    r.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 5 });
    var s = try Surface.init(testing.allocator, 20, 5);
    defer s.deinit(testing.allocator);
    r.control.sem_state.focused = true;
    r.control.render(&s);

    // Scrollback: "output" at row 0
    try testing.expectEqualStrings("o", s.at(0, 0).glyph());
    // Input row (row 4): "> x"
    try testing.expectEqualStrings(">", s.at(0, 4).glyph());
    try testing.expectEqualStrings(" ", s.at(1, 4).glyph());
    try testing.expectEqualStrings("x", s.at(2, 4).glyph());
}

test "Repl: role = .region, focusable, no native widget" {
    const r = TestRepl.init();
    try testing.expectEqual(core.Role.region, r.control.role);
    try testing.expect(r.control.on_key != null);
    try testing.expect(r.control.vtable.widget == null);
}

test "Repl: empty command not pushed to history" {
    var r = TestRepl.init();
    _ = r.control.on_key.?(&r.control, '\r'); // Enter with empty input
    try testing.expectEqual(@as(usize, 0), r.histCount());
}

test "Repl: Backspace in input works through delegation" {
    var r = TestRepl.init();
    _ = r.control.on_key.?(&r.control, 'A');
    _ = r.control.on_key.?(&r.control, 'B');
    _ = r.control.on_key.?(&r.control, '\x08');
    try testing.expectEqualStrings("A", r.console.inputSlice());
}
