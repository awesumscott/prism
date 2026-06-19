//! `Calendar` — a month grid showing one calendar month.
//!
//! Given `year` / `month` fields, renders a 7-column grid (`Su Mo Tu We Th Fr Sa` header row +
//! day-number rows). The `selected_day` (1-based, 0 = none) is highlighted with the theme accent
//! color. Arrow keys move the selection: Left/Right = ±1 day, Up/Down = ±1 week. Wrapping across
//! month boundaries is intentionally NOT done (the owning DatePicker navigates months). Enter/Space
//! are not consumed here (the DatePicker may act on them). An optional `*Signal(u8)` binding keeps
//! `selected_day` in sync with external state.
//!
//! **Date math is PURE** — never reads a clock. Year/month/selected_day are all caller inputs.
//! The weekday algorithm is Sakamoto's method, unit-tested against known dates below.
//!
//! **Semantic face**: `role = .group`, focusable.
//! **Composite layout**: constant 8 rows tall (1 header + 6 week rows — the max any month needs +
//! one spare). Minimum width = 20 columns (`Su Mo Tu We Th Fr Sa`). `w==0`/`h==0` guards in place.

const std = @import("std");
const core = @import("../core/core.zig");
const render = @import("../render/render.zig");
const Signal = @import("../reactivity/reactivity.zig").Signal;
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;

/// Minimum render width: "Su Mo Tu We Th Fr Sa" = 20 columns.
pub const CAL_MIN_W: u16 = 20;
/// Fixed allocated rows: 1 header + 6 week rows = 7. We expose 8 so a parent can leave a gap.
pub const CAL_ROWS: u16 = 8;

/// Weekday of the 1st of year/month (0 = Sunday … 6 = Saturday).
/// Sakamoto's method — valid for all Gregorian dates (year ≥ 1583).
pub fn weekdayOf1st(year: u16, month: u8) u8 {
    const t = [_]u8{ 0, 3, 2, 5, 0, 3, 5, 1, 4, 6, 2, 4 };
    var y: u32 = year;
    if (month < 3) y -= 1;
    const w = (y + y / 4 - y / 100 + y / 400 + t[month - 1] + 1) % 7;
    return @intCast(w);
}

/// Number of days in the given month (handles leap years).
pub fn daysInMonth(year: u16, month: u8) u8 {
    return switch (month) {
        1, 3, 5, 7, 8, 10, 12 => 31,
        4, 6, 9, 11 => 30,
        2 => if (isLeap(year)) 29 else 28,
        else => 30,
    };
}

fn isLeap(year: u16) bool {
    return (year % 4 == 0 and year % 100 != 0) or (year % 400 == 0);
}

pub const Calendar = struct {
    control: Control,
    year: u16 = 2025,
    month: u8 = 1, // 1-based (1 = January … 12 = December)
    /// Selected day (1-based). 0 = no selection.
    selected_day: u8 = 1,
    /// Optional bound signal. When set, `currentDay()` reads through it; `setDay()` writes it.
    day_sig: ?*Signal(u8) = null,
    /// Per-instance foreground override. `.default` ⇒ theme fg.
    fg: Color = .default,

    const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = arrangeFn,
        .render = renderFn,
        .children = childrenFn,
        // widget = null — composite cell control; no WidgetKind variant added. `owner_draw` ⇒ the native
        // backend rasterizes its month-grid cell render to pixels rather than leaving it blank (display-only
        // in native mode — keyboard day-navigation rides the focused control, not native clicks).
        .owner_draw = true,
    };

    pub fn init(year: u16, month: u8) Calendar {
        return .{
            .control = .{
                .vtable = &vtable,
                .role = .group,
                .on_key = onKey,
            },
            .year = year,
            .month = month,
            .selected_day = 1,
        };
    }

    // ── Signal binding ────────────────────────────────────────────────────────────────────────────

    pub fn bindDay(self: *Calendar, sig: *Signal(u8)) void {
        if (self.day_sig) |old| old.unsubscribe(&self.control);
        self.day_sig = sig;
        sig.subscribe(&self.control, .visual);
        self.selected_day = sig.get();
    }

    pub fn unbindDay(self: *Calendar) void {
        if (self.day_sig) |s| {
            s.unsubscribe(&self.control);
            self.day_sig = null;
        }
    }

    /// Current effective selected day (reads through signal if bound).
    pub fn currentDay(self: *const Calendar) u8 {
        return if (self.day_sig) |s| s.get() else self.selected_day;
    }

    /// Set the selected day. Clamps to valid range [0, daysInMonth]. Fires signal if bound.
    pub fn setDay(self: *Calendar, d: u8) void {
        const max = daysInMonth(self.year, self.month);
        const clamped: u8 = if (d == 0) 0 else @min(d, max);
        self.selected_day = clamped;
        if (self.day_sig) |s| s.set(clamped);
        self.control.invalidate(.visual);
    }

    // ── vtable ────────────────────────────────────────────────────────────────────────────────────

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        _ = c; _ = ctx;
        if (avail.h == 0 or avail.w == 0) return .{ .w = 0, .h = 0 };
        return .{
            .w = @min(CAL_MIN_W, avail.w),
            .h = @min(CAL_ROWS, avail.h),
        };
    }

    fn arrangeFn(c: *Control, final: Rect) void {
        _ = c;
        _ = final;
    }

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const Calendar = @fieldParentPtr("control", c);
        const r = c.rect;
        if (r.w == 0 or r.h == 0) return;
        const end_x = r.x +| r.w;

        const base: Color = if (self.fg == .default) s.theme.color(.fg) else self.fg;
        const accent = s.theme.color(.accent);
        const border = s.theme.color(.border);

        // Header row — always at row 0
        const header = "Su Mo Tu We Th Fr Sa";
        _ = render.drawText(s, r.x, r.y, end_x, header, border);
        if (r.h < 2) return;

        const first_dow = weekdayOf1st(self.year, self.month);
        const days = daysInMonth(self.year, self.month);
        const sel = self.currentDay();

        var day: u8 = 1;
        var grid_row: u16 = 1; // row 0 is the header
        var col: u8 = first_dow; // 0 = Su … 6 = Sa

        while (day <= days) {
            if (grid_row >= CAL_ROWS or grid_row >= r.h) break;
            // Each column occupies 2 chars at offset col*3 (col 0..5: 3-wide with trailing space;
            // col 6: 2-wide, no trailing space needed because it's the last column).
            while (col < 7 and day <= days) {
                const cell_x: u16 = r.x +| (@as(u16, col) * 3);
                if (cell_x + 2 > end_x) break; // not enough room
                var buf: [2]u8 = undefined;
                const day_str = std.fmt.bufPrint(&buf, "{d:>2}", .{day}) catch "??";
                const color: Color = if (sel != 0 and day == sel) accent else base;
                _ = render.drawText(s, cell_x, r.y +| grid_row, cell_x + 2, day_str, color);
                col += 1;
                day += 1;
            }
            col = 0;
            grid_row += 1;
        }
    }

    fn childrenFn(c: *const Control) []const *Control {
        _ = c;
        return &.{};
    }

    fn onKey(c: *Control, key: u21) bool {
        const self: *Calendar = @fieldParentPtr("control", c);
        const cur = self.currentDay();
        const max = daysInMonth(self.year, self.month);
        switch (key) {
            0xF005 => { // Right → next day
                if (cur < max) { self.setDay(cur + 1); return true; }
                return false;
            },
            0xF004 => { // Left → prev day
                if (cur > 1) { self.setDay(cur - 1); return true; }
                return false;
            },
            0xF002 => { // Down → next week
                if (cur + 7 <= max) { self.setDay(cur + 7); return true; }
                return false;
            },
            0xF003 => { // Up → prev week
                if (cur > 7) { self.setDay(cur - 7); return true; }
                return false;
            },
            else => return false,
        }
    }
};

// ── tests ─────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

test "Calendar: weekdayOf1st — Sakamoto against known dates" {
    // Verified against https://www.timeanddate.com/calendar/
    try testing.expectEqual(@as(u8, 3), weekdayOf1st(2025, 1)); // 2025-01-01 = Wednesday
    try testing.expectEqual(@as(u8, 6), weekdayOf1st(2000, 1)); // 2000-01-01 = Saturday
    try testing.expectEqual(@as(u8, 2), weekdayOf1st(2000, 2)); // 2000-02-01 = Tuesday
    try testing.expectEqual(@as(u8, 5), weekdayOf1st(2024, 3)); // 2024-03-01 = Friday (leap)
    try testing.expectEqual(@as(u8, 3), weekdayOf1st(1999, 12)); // 1999-12-01 = Wednesday
    try testing.expectEqual(@as(u8, 0), weekdayOf1st(2025, 6));  // 2025-06-01 = Sunday
    try testing.expectEqual(@as(u8, 4), weekdayOf1st(2026, 1));  // 2026-01-01 = Thursday
    try testing.expectEqual(@as(u8, 1), weekdayOf1st(2024, 1));  // 2024-01-01 = Monday
}

test "Calendar: daysInMonth — 28/29/30/31 all correct" {
    try testing.expectEqual(@as(u8, 31), daysInMonth(2025, 1));
    try testing.expectEqual(@as(u8, 28), daysInMonth(2025, 2));  // not a leap year
    try testing.expectEqual(@as(u8, 29), daysInMonth(2024, 2));  // 2024 is a leap year
    try testing.expectEqual(@as(u8, 30), daysInMonth(2025, 4));
    try testing.expectEqual(@as(u8, 31), daysInMonth(2025, 12));
    try testing.expectEqual(@as(u8, 29), daysInMonth(2000, 2));  // divisible by 400 = leap
    try testing.expectEqual(@as(u8, 28), daysInMonth(1900, 2));  // divisible by 100, not 400 = not leap
}

test "Calendar: isLeap" {
    try testing.expect(isLeap(2000));  // div 400
    try testing.expect(!isLeap(1900)); // div 100, not 400
    try testing.expect(isLeap(2024));  // div 4, not 100
    try testing.expect(!isLeap(2025)); // not div 4
}

test "Calendar: init defaults" {
    const cal = Calendar.init(2025, 6);
    try testing.expectEqual(@as(u16, 2025), cal.year);
    try testing.expectEqual(@as(u8, 6), cal.month);
    try testing.expectEqual(@as(u8, 1), cal.selected_day);
    try testing.expectEqual(core.Role.group, cal.control.role);
    try testing.expect(cal.control.on_key != null);
    try testing.expect(cal.control.vtable.widget == null);
}

test "Calendar: measure clamps to avail; zero avail → zero size" {
    var cal = Calendar.init(2025, 6);
    const d = cal.control.measure(.{ .w = 80, .h = 40 }, core.layout.cell);
    try testing.expectEqual(CAL_MIN_W, d.w);
    try testing.expectEqual(CAL_ROWS, d.h);
    const z = cal.control.measure(.{ .w = 0, .h = 0 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 0), z.w);
    try testing.expectEqual(@as(u16, 0), z.h);
}

test "Calendar: setDay clamps to daysInMonth; 0 is a valid no-selection value" {
    var cal = Calendar.init(2025, 2); // February 2025 = 28 days
    cal.setDay(99);
    try testing.expectEqual(@as(u8, 28), cal.currentDay());
    cal.setDay(0);
    try testing.expectEqual(@as(u8, 0), cal.currentDay());
    cal.setDay(15);
    try testing.expectEqual(@as(u8, 15), cal.currentDay());
}

test "Calendar: arrow keys move selection; boundary returns false (no wrap)" {
    var cal = Calendar.init(2026, 1); // January 2026 = 31 days
    cal.setDay(5);
    try testing.expect(cal.control.on_key.?(&cal.control, 0xF005)); // Right → 6
    try testing.expectEqual(@as(u8, 6), cal.currentDay());
    try testing.expect(cal.control.on_key.?(&cal.control, 0xF004)); // Left → 5
    try testing.expectEqual(@as(u8, 5), cal.currentDay());
    try testing.expect(cal.control.on_key.?(&cal.control, 0xF002)); // Down → 12
    try testing.expectEqual(@as(u8, 12), cal.currentDay());
    try testing.expect(cal.control.on_key.?(&cal.control, 0xF003)); // Up → 5
    try testing.expectEqual(@as(u8, 5), cal.currentDay());
    // boundary cases
    cal.setDay(1);
    try testing.expect(!cal.control.on_key.?(&cal.control, 0xF004)); // Left at day 1 = false
    cal.setDay(31);
    try testing.expect(!cal.control.on_key.?(&cal.control, 0xF005)); // Right at day 31 = false
    // other keys not consumed
    try testing.expect(!cal.control.on_key.?(&cal.control, 'x'));
}

test "Calendar: signal binding drives selectedDay + invalidates; unbind stops it" {
    var sig = Signal(u8).init(10);
    var cal = Calendar.init(2025, 6);
    cal.bindDay(&sig);
    cal.control.needs_render = false;
    sig.set(15);
    try testing.expect(cal.control.needs_render);
    try testing.expectEqual(@as(u8, 15), cal.currentDay());
    cal.unbindDay();
    cal.control.needs_render = false;
    sig.set(20);
    try testing.expect(!cal.control.needs_render); // unbound — no invalidate
}

test "Calendar: header row renders 'Su' at x=0 (ascii7 — glyphs don't affect ASCII text)" {
    var cal = Calendar.init(2025, 6);
    _ = cal.control.measure(.{ .w = 24, .h = 8 }, core.layout.cell);
    cal.control.arrange(.{ .x = 0, .y = 0, .w = 24, .h = 8 });
    var s = try Surface.init(testing.allocator, 24, 8);
    defer s.deinit(testing.allocator);
    cal.control.render(&s);
    try testing.expectEqualStrings("S", s.at(0, 0).glyph());
    try testing.expectEqualStrings("u", s.at(1, 0).glyph());
    try testing.expectEqualStrings("M", s.at(3, 0).glyph()); // "Mo" at x=3
    try testing.expectEqualStrings("o", s.at(4, 0).glyph());
    try testing.expectEqualStrings("S", s.at(18, 0).glyph()); // "Sa" at x=18
    try testing.expectEqualStrings("a", s.at(19, 0).glyph());
}

test "Calendar: June 2025 (first_dow=0 Sunday) places ' 1' at col 0 x=0 row 1" {
    // weekdayOf1st(2025, 6) = 0 → day 1 in the Sunday column at x=0
    var cal = Calendar.init(2025, 6);
    cal.setDay(0); // no accent highlight
    _ = cal.control.measure(.{ .w = 24, .h = 8 }, core.layout.cell);
    cal.control.arrange(.{ .x = 0, .y = 0, .w = 24, .h = 8 });
    var s = try Surface.init(testing.allocator, 24, 8);
    defer s.deinit(testing.allocator);
    cal.control.render(&s);
    // " 1" right-padded in 2-char field → space then '1' at x=0,1 of row 1
    try testing.expectEqualStrings(" ", s.at(0, 1).glyph());
    try testing.expectEqualStrings("1", s.at(1, 1).glyph());
    // " 2" → Monday column at x=3
    try testing.expectEqualStrings(" ", s.at(3, 1).glyph());
    try testing.expectEqualStrings("2", s.at(4, 1).glyph());
}

test "Calendar: Jan 2026 (first_dow=4 Thursday) places ' 1' at col 4 x=12 row 1" {
    // weekdayOf1st(2026, 1) = 4 → day 1 in Thursday column; col 4 offset = 4*3 = 12
    var cal = Calendar.init(2026, 1);
    cal.setDay(0);
    _ = cal.control.measure(.{ .w = 24, .h = 8 }, core.layout.cell);
    cal.control.arrange(.{ .x = 0, .y = 0, .w = 24, .h = 8 });
    var s = try Surface.init(testing.allocator, 24, 8);
    defer s.deinit(testing.allocator);
    cal.control.render(&s);
    // Sunday..Wednesday columns (x=0..11) in row 1 are blank
    try testing.expectEqualStrings(" ", s.at(0, 1).glyph());
    try testing.expectEqualStrings(" ", s.at(3, 1).glyph());
    // " 1" at Thursday col (x=12)
    try testing.expectEqualStrings(" ", s.at(12, 1).glyph());
    try testing.expectEqualStrings("1", s.at(13, 1).glyph());
}

test "Calendar: selected day renders in accent color" {
    var cal = Calendar.init(2025, 6); // June 2025, first_dow=0
    cal.setDay(1); // select day 1
    _ = cal.control.measure(.{ .w = 24, .h = 8 }, core.layout.cell);
    cal.control.arrange(.{ .x = 0, .y = 0, .w = 24, .h = 8 });
    var s = try Surface.init(testing.allocator, 24, 8);
    defer s.deinit(testing.allocator);
    cal.control.render(&s);
    // Day 1 is at x=0,1 row 1. The accent color for the default theme is .yellow.
    try testing.expectEqual(core.Color.yellow, s.at(0, 1).fg);
    try testing.expectEqual(core.Color.yellow, s.at(1, 1).fg);
}
