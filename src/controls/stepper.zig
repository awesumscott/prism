//! `Stepper` — a horizontal Wizard step indicator: `① ─ ② ─ ③` (ascii7: `(1)-(2)-(3)`).
//!
//! **Step states**: steps before `current` = done (accent color); the current step = highlighted
//! (accent, bracketed); steps after current = pending (fg, dimmer). Each step renders as a circled
//! digit in unicode (①–⑨, then `(N)` fallback for N > 9 or ascii7 tier).
//!
//! **Value model**: holds a `current: usize` index into `[0, step_count)`. Two modes — either a direct
//! `setCurrent` or a bound `*Signal(usize)`. Both clamp to `[0, step_count - 1]`.
//!
//! **Keys**: Left (0xF004) moves back one step; Right (0xF005) advances one step (clamped, no wrap).
//! Tab/Escape NOT consumed.
//!
//! **Semantic face**: `role = .group`, focusable. No child Controls — steps are inline text.
//!
//! **Widget**: `null` — cell-composite only, no native widget mapping in this wave.

const std = @import("std");
const core = @import("../core/core.zig");
const render = @import("../render/render.zig");
const Signal = @import("../reactivity/reactivity.zig").Signal;
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;
const glyphs = core.glyphs;

// Unicode circled digits ①–⑨ (U+2460–U+2468), encoded as UTF-8.
// For steps 1–9 in unicode tier; ascii7/cp437 fall back to "(N)".
const circled_digits = [_][]const u8{
    "\xe2\x91\xa0", // ① U+2460
    "\xe2\x91\xa1", // ② U+2461
    "\xe2\x91\xa2", // ③ U+2462
    "\xe2\x91\xa3", // ④ U+2463
    "\xe2\x91\xa4", // ⑤ U+2464
    "\xe2\x91\xa5", // ⑥ U+2465
    "\xe2\x91\xa6", // ⑦ U+2466
    "\xe2\x91\xa7", // ⑧ U+2467
    "\xe2\x91\xa8", // ⑨ U+2468
};

/// Connector between steps: ` ─ ` (unicode) or `-` (ascii7/cp437). Single cell wide per side.
fn connector() []const u8 {
    return switch (glyphs.current()) {
        .ascii7, .cp437 => "-",
        .unicode => "\xe2\x94\x80", // U+2500 ─
    };
}

/// Step indicator glyph: ①–⑨ for unicode; "(N)" for ascii7/cp437 or N > 9.
fn stepGlyph(n: usize, buf: []u8) []const u8 {
    const one_based = n + 1; // display as 1-based
    if (glyphs.current() == .unicode and one_based >= 1 and one_based <= 9) {
        return circled_digits[one_based - 1];
    }
    // ascii7 / cp437 / large step: "(N)"
    return std.fmt.bufPrint(buf, "({d})", .{one_based}) catch "(??)";
}

pub const Stepper = struct {
    control: Control,
    /// Total number of steps (>= 1; normalised to 1 if 0).
    step_count: usize,
    /// Current step index (0-based, clamped to [0, step_count - 1]).
    current: usize = 0,
    /// Optional bound signal.
    step_sig: ?*Signal(usize) = null,
    /// Per-instance foreground override. `.default` ⇒ theme `fg`.
    fg: Color = .default,
    /// Optional callback on step change.
    on_change: ?*const fn (*Control, step: usize, ctx: ?*anyopaque) void = null,

    /// Public `set_value` action: advance one step (coarse agent-facing verb for wizard-step navigation).
    const actions = [_]core.Action{.{ .verb = .set_value, .handler = nextStepHandler }};

    fn nextStepHandler(c: *Control, _: ?*anyopaque) void {
        const self: *Stepper = @fieldParentPtr("control", c);
        const cur = self.currentStep();
        if (cur + 1 < self.step_count) self.setCurrent(cur + 1);
    }

    const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = arrangeFn,
        .render = renderFn,
        .children = childrenFn,
        // widget = null — cell-composite only
    };

    pub fn init(step_count: usize, current: usize) Stepper {
        const n = if (step_count == 0) 1 else step_count;
        return .{
            .control = .{
                .vtable = &vtable,
                .role = .group,
                .actions = &actions,
                .on_key = onKey,
            },
            .step_count = n,
            .current = @min(current, n - 1),
        };
    }

    pub fn currentStep(self: *const Stepper) usize {
        const raw = if (self.step_sig) |s| s.get() else self.current;
        return @min(raw, self.step_count - 1);
    }

    pub fn setCurrent(self: *Stepper, s: usize) void {
        const clamped = @min(s, self.step_count - 1);
        const old = self.currentStep();
        self.current = clamped;
        if (self.step_sig) |sig| sig.set(clamped);
        if (clamped != old) {
            self.control.invalidate(.visual);
            if (self.on_change) |h| h(&self.control, clamped, self.control.ctx);
        }
    }

    /// Bind to a `Signal(usize)`. Reads through the signal; `sig.set(s)` drives the stepper.
    pub fn bindStep(self: *Stepper, sig: *Signal(usize)) void {
        if (self.step_sig) |old| old.unsubscribe(&self.control);
        self.step_sig = sig;
        sig.subscribe(&self.control, .visual);
        self.current = @min(sig.get(), self.step_count - 1);
    }

    pub fn unbind(self: *Stepper) void {
        if (self.step_sig) |s| {
            s.unsubscribe(&self.control);
            self.step_sig = null;
        }
    }

    // ── step glyph width in cells ───────────────────────────────────────────────────────────────

    fn stepWidth(n: usize, ctx: core.LayoutContext) u16 {
        // unicode circled digit = 1 cell wide; ascii7 "(N)" = 3 chars for single-digit, etc.
        var buf: [16]u8 = undefined;
        return ctx.textWidth(stepGlyph(n, &buf));
    }

    fn connectorWidth(ctx: core.LayoutContext) u16 {
        return ctx.textWidth(connector());
    }

    fn stripWidth(self: *const Stepper, ctx: core.LayoutContext) u16 {
        const n = self.step_count;
        if (n == 0) return 0;
        var w: u16 = 0;
        const conn_w = connectorWidth(ctx);
        for (0..n) |i| {
            w +|= stepWidth(i, ctx);
            if (i + 1 < n) {
                // " connector " — space on each side
                w +|= 1 +| conn_w +| 1;
            }
        }
        return w;
    }

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *Stepper = @fieldParentPtr("control", c);
        if (avail.h == 0 or avail.w == 0) return .{ .w = 0, .h = 0 };
        const w = @min(self.stripWidth(ctx), avail.w);
        return .{ .w = w, .h = @min(ctx.line_height, avail.h) };
    }

    fn arrangeFn(c: *Control, final: Rect) void {
        _ = c;
        _ = final;
    }

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const Stepper = @fieldParentPtr("control", c);
        const r = c.rect;
        if (r.w == 0 or r.h == 0 or self.step_count == 0) return;

        const base_fg: Color = if (self.fg == .default) s.theme.color(.fg) else self.fg;
        const accent = s.theme.color(.accent);
        const end = r.x +| r.w;
        const cur = self.currentStep();
        const conn = connector();

        var x = r.x;
        var glyph_buf: [16]u8 = undefined;
        for (0..self.step_count) |i| {
            if (x >= end) break;
            // Determine color: done or current = accent; pending = fg
            const col: Color = if (i <= cur) accent else base_fg;
            const glyph = stepGlyph(i, &glyph_buf);
            x = render.drawText(s, x, r.y, end, glyph, col);
            if (i + 1 < self.step_count) {
                // Connector: color is accent if both endpoints are done-or-current (i <= cur),
                // meaning the connector between step i and i+1 is "complete" when cur > i.
                const conn_col: Color = if (i < cur) accent else base_fg;
                x = render.drawText(s, x, r.y, end, " ", base_fg);
                x = render.drawText(s, x, r.y, end, conn, conn_col);
                x = render.drawText(s, x, r.y, end, " ", base_fg);
            }
        }
    }

    fn childrenFn(c: *const Control) []const *Control {
        _ = c;
        return &.{};
    }

    fn onKey(c: *Control, key: u21) bool {
        const self: *Stepper = @fieldParentPtr("control", c);
        switch (key) {
            0xF004 => { // Left — previous step
                const cur = self.currentStep();
                if (cur > 0) self.setCurrent(cur - 1);
                return true;
            },
            0xF005 => { // Right — next step
                const cur = self.currentStep();
                if (cur + 1 < self.step_count) self.setCurrent(cur + 1);
                return true;
            },
            '\t', 0x1B => return false,
            else => return false,
        }
    }
};

// ── tests ──────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

test "Stepper: init clamps current to step_count-1" {
    var st = Stepper.init(3, 99);
    try testing.expectEqual(@as(usize, 2), st.currentStep());
}

test "Stepper: step_count=0 normalised to 1" {
    const st = Stepper.init(0, 0);
    try testing.expectEqual(@as(usize, 1), st.step_count);
}

test "Stepper: setCurrent clamps, fires callback on change only" {
    var fired: u32 = 0;
    const cb = struct {
        fn f(_: *Control, _: usize, ctx: ?*anyopaque) void {
            const p: *u32 = @ptrCast(@alignCast(ctx.?));
            p.* += 1;
        }
    }.f;
    var st = Stepper.init(4, 0);
    st.on_change = cb;
    st.control.ctx = &fired;

    st.setCurrent(2);
    try testing.expectEqual(@as(usize, 2), st.currentStep());
    try testing.expectEqual(@as(u32, 1), fired);

    st.setCurrent(2); // same value — no callback
    try testing.expectEqual(@as(u32, 1), fired);

    st.setCurrent(99); // clamps to 3
    try testing.expectEqual(@as(usize, 3), st.currentStep());
}

test "Stepper: Left/Right key; clamped at boundaries" {
    var st = Stepper.init(3, 1);

    try testing.expect(st.control.on_key.?(&st.control, 0xF004)); // Left → 0
    try testing.expectEqual(@as(usize, 0), st.currentStep());
    try testing.expect(st.control.on_key.?(&st.control, 0xF004)); // Left at 0 — stays, consumed
    try testing.expectEqual(@as(usize, 0), st.currentStep());

    try testing.expect(st.control.on_key.?(&st.control, 0xF005)); // Right → 1
    try testing.expectEqual(@as(usize, 1), st.currentStep());
    try testing.expect(st.control.on_key.?(&st.control, 0xF005)); // Right → 2
    try testing.expectEqual(@as(usize, 2), st.currentStep());
    try testing.expect(st.control.on_key.?(&st.control, 0xF005)); // Right at last — stays
    try testing.expectEqual(@as(usize, 2), st.currentStep());
}

test "Stepper: Tab/Escape not consumed" {
    var st = Stepper.init(3, 0);
    try testing.expect(!st.control.on_key.?(&st.control, '\t'));
    try testing.expect(!st.control.on_key.?(&st.control, 0x1B));
}

test "Stepper: signal binding — sig.set drives step, invalidates control" {
    var sig = Signal(usize).init(0);
    var st = Stepper.init(4, 0);
    st.bindStep(&sig);
    st.control.needs_render = false;
    sig.set(2);
    try testing.expect(st.control.needs_render);
    try testing.expectEqual(@as(usize, 2), st.currentStep());
}

test "Stepper: unbind stops signal invalidation" {
    var sig = Signal(usize).init(0);
    var st = Stepper.init(4, 0);
    st.bindStep(&sig);
    st.unbind();
    st.control.needs_render = false;
    sig.set(3);
    try testing.expect(!st.control.needs_render);
}

test "Stepper: setCurrent writes signal when bound" {
    var sig = Signal(usize).init(0);
    var st = Stepper.init(4, 0);
    st.bindStep(&sig);
    st.setCurrent(3);
    try testing.expectEqual(@as(usize, 3), sig.get());
}

test "Stepper: measure returns non-zero for 3-step indicator (ascii7)" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    // ascii7: "(1)-(2)-(3)" = 3 + 1+1+1 + 3 + 1+1+1 + 3 = 15
    var st = Stepper.init(3, 0);
    const d = st.control.measure(.{ .w = 40, .h = 5 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 1), d.h);
    try testing.expectEqual(@as(u16, 15), d.w);
}

test "Stepper: measure clamps to avail.w" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    var st = Stepper.init(5, 0);
    const d = st.control.measure(.{ .w = 5, .h = 5 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 5), d.w);
}

test "Stepper: avail.h == 0 returns zero" {
    var st = Stepper.init(3, 0);
    const d = st.control.measure(.{ .w = 40, .h = 0 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 0), d.h);
}

test "Stepper: children always empty" {
    var st = Stepper.init(3, 1);
    try testing.expectEqual(@as(usize, 0), st.control.vtable.children(&st.control).len);
}

test "Stepper: role = .group, focusable, no native widget" {
    const st = Stepper.init(3, 0);
    try testing.expectEqual(core.Role.group, st.control.role);
    try testing.expect(st.control.on_key != null);
    try testing.expect(st.control.vtable.widget == null);
}

test "Stepper: render — done steps in accent, pending in fg, connector follows (ascii7)" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    // 3 steps, current=1 (step 2 highlighted): "(1)-(2)-(3)"
    // Positions: (1)=0-2, ' '=3, -=4, ' '=5, (2)=6-8, ' '=9, -=10, ' '=11, (3)=12-14
    var st = Stepper.init(3, 1);
    _ = st.control.measure(.{ .w = 40, .h = 5 }, core.layout.cell);
    st.control.arrange(.{ .x = 0, .y = 0, .w = 40, .h = 5 });
    var s = try Surface.init(testing.allocator, 40, 5);
    defer s.deinit(testing.allocator);
    st.control.render(&s);

    // Step 1 "(1)" at 0-2: done → accent
    try testing.expectEqualStrings("(", s.at(0, 0).glyph());
    try testing.expectEqual(core.Color.yellow, s.at(0, 0).fg);
    // Connector at 4: done side → accent
    try testing.expectEqualStrings("-", s.at(4, 0).glyph());
    try testing.expectEqual(core.Color.yellow, s.at(4, 0).fg);
    // Step 2 "(2)" at 6-8: current → accent
    try testing.expectEqualStrings("(", s.at(6, 0).glyph());
    try testing.expectEqual(core.Color.yellow, s.at(6, 0).fg);
    // Connector at 10: between current (1) and pending (2) → fg
    try testing.expectEqualStrings("-", s.at(10, 0).glyph());
    try testing.expectEqual(core.Color.green, s.at(10, 0).fg);
    // Step 3 "(3)" at 12-14: pending → fg
    try testing.expectEqualStrings("(", s.at(12, 0).glyph());
    try testing.expectEqual(core.Color.green, s.at(12, 0).fg);
}

test "Stepper: single step renders without connector" {
    const saved = glyphs.mode;
    glyphs.force(.ascii7);
    defer glyphs.mode = saved;

    var st = Stepper.init(1, 0);
    _ = st.control.measure(.{ .w = 40, .h = 5 }, core.layout.cell);
    st.control.arrange(.{ .x = 0, .y = 0, .w = 40, .h = 5 });
    var s = try Surface.init(testing.allocator, 40, 5);
    defer s.deinit(testing.allocator);
    st.control.render(&s);
    // Just "(1)" at accent
    try testing.expectEqualStrings("(", s.at(0, 0).glyph());
    try testing.expectEqual(core.Color.yellow, s.at(0, 0).fg);
}

test "Stepper: semantic face — set_value action advances one step" {
    var st = Stepper.init(4, 1);
    try testing.expectEqual(@as(usize, 1), st.control.actions.len);
    try testing.expectEqual(core.Verb.set_value, st.control.actions[0].verb);
    st.control.actions[0].handler.?(&st.control, null);
    try testing.expectEqual(@as(usize, 2), st.currentStep());
    // at last step: no-op (no wrap)
    st.setCurrent(3);
    st.control.actions[0].handler.?(&st.control, null);
    try testing.expectEqual(@as(usize, 3), st.currentStep());
}
