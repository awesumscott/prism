//! `Calendar` — a month grid showing one calendar month.
//!
//! Given `year` / `month` fields, renders a 7-column grid (`Su Mo Tu We Th Fr Sa` header row +
//! day-number rows). The `selected_day` (1-based, null = none; `currentDay()`, `setDay`, the bound signal and
//! the semantic value state none as 0) is highlighted with the theme accent
//! color. `month` is std's `Month`. Arrow keys move the selection: Left/Right = ±1 day, Up/Down = ±1 week; with no selection any
//! arrow selects day 1. Wrapping across month boundaries is intentionally NOT done (the owning DatePicker
//! navigates months). Enter/Space
//! are not consumed here (the DatePicker may act on them). An optional `*Signal(u8)` binding keeps
//! `selected_day` in sync with external state.
//!
//! **Date math is PURE** — never reads a clock. Year/month/selected_day are all caller inputs. Dates are
//! PROLEPTIC GREGORIAN (the leap rule applies to every year, 1..9999); `init` refuses a month outside
//! 1..12 or a year outside 1..9999 with `error.InvalidDate`, and `daysInMonth` takes its lengths from
//! `std.time.epoch`. A bound day signal is clamped to the month's length at read (`currentDay`).
//! The weekday algorithm is Sakamoto's method, unit-tested against known dates below.
//!
//! **Semantic face**: `role = .group`, focusable.
//! **Composite layout**: constant 8 rows tall (1 header + 6 week rows — the max any month needs +
//! one spare). Minimum width = 20 columns (`Su Mo Tu We Th Fr Sa`). `w==0`/`h==0` guards in place.

const std = @import("std");
const core = @import("../core/core.zig");
const Keystroke = core.Keystroke;
const render = @import("../render/render.zig");
const pixel_surface = render.pixel_surface;
const PixelPainter = pixel_surface.PixelPainter;
const PixelRect = pixel_surface.PixelRect;
const Signal = @import("../reactivity/reactivity.zig").Signal;
const bindOptional = @import("../reactivity/reactivity.zig").bindOptional;
const unbindOptional = @import("../reactivity/reactivity.zig").unbindOptional;
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;
const Theme = core.Theme;

/// Minimum render width: "Su Mo Tu We Th Fr Sa" = 20 columns.
pub const CAL_MIN_W: u16 = 20;
/// Fixed allocated rows: 1 header + 6 week rows = 7. We expose 8 so a parent can leave a gap.
pub const CAL_ROWS: u16 = 8;

/// What a date constructor refuses: a month outside 1..12, a year outside 1..9999 (the proleptic
/// Gregorian calendar: the leap rule is applied to every year, however early), or a day outside
/// 1..`daysInMonth`. Maps to PRISM_ERR_ARG at the C ABI.
pub const DateError = error{InvalidDate};

/// Whether `year`/`month` name a month the grid can show (month 1..12, year 1..9999, proleptic Gregorian).
pub fn validMonth(year: u16, month: u8) bool {
    return year >= 1 and year <= 9999 and month >= 1 and month <= 12;
}

/// `month` as std's month enum. A month outside 1..12 is a caller bug (the constructors refuse it); it
/// is asserted here rather than silently given a length.
fn monthOf(month: u8) Month {
    std.debug.assert(month >= 1 and month <= 12);
    return @fromBackingInt(@intCast(month));
}

/// std's month enum: what a `Calendar` stores and a `.date` semantic value carries.
pub const Month = std.time.epoch.Month;

/// Weekday of the 1st of year/month (0 = Sunday … 6 = Saturday).
/// Sakamoto's method — valid for all Gregorian dates (year ≥ 1583; proleptic before). `month` is 1..12.
pub fn weekdayOf1st(year: u16, month: u8) u8 {
    return weekdayOfFirst(year, monthOf(month));
}

/// `weekdayOf1st` for a month already known to be valid.
pub fn weekdayOfFirst(year: u16, month: Month) u8 {
    const t = [_]u8{ 0, 3, 2, 5, 0, 3, 5, 1, 4, 6, 2, 4 };
    var y: u32 = year;
    const m = @backingInt(month);
    if (m < 3) y -|= 1;
    const w = (y + y / 4 - y / 100 + y / 400 + t[m - 1] + 1) % 7;
    return @intCast(w);
}

/// Number of days in the given month (handles leap years). `month` is 1..12.
pub fn daysInMonth(year: u16, month: u8) u8 {
    return daysIn(year, monthOf(month));
}

/// `daysInMonth` for a month already known to be valid.
pub fn daysIn(year: u16, month: Month) u8 {
    return std.time.epoch.getDaysInMonth(year, month);
}

fn isLeap(year: u16) bool {
    return std.time.epoch.isLeapYear(year);
}

pub const Calendar = struct {
    control: Control,
    year: u16 = 2025,
    month: Month = .jan,
    /// Selected day (1-based); null = no selection. The 0 of `day_sig` and of the semantic edge is read at
    /// those edges only (`rawDay`, `semanticValueFn`); write it with `setDay`.
    selected_day: ?u5 = 1,
    /// Optional bound signal. When set, `currentDay()` reads through it; `setDay()` writes it.
    day_sig: ?*Signal(u8) = null,
    /// Per-instance foreground override. `.default` ⇒ theme fg.
    fg: Color = .default,

    const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = core.noopArrange,
        .render = renderFn,
        .children = core.noopChildren,
        .paint = paintFn,
        // widget = null — composite cell control; no WidgetKind variant added. `owner_draw` ⇒ the native
        // backend rasterizes its month-grid cell render to pixels rather than leaving it blank (display-only
        // in native mode — keyboard day-navigation rides the focused control, not native clicks).
        .owner_draw = true,
        .semanticValue = semanticValueFn,
    };

    /// A grid for `year`/`month` with day 1 selected. `error.InvalidDate` for a month outside 1..12 or a
    /// year outside 1..9999.
    pub fn init(year: u16, month: u8) DateError!Calendar {
        if (!validMonth(year, month)) return error.InvalidDate;
        return .{
            .control = .{
                .vtable = &vtable,
                .role = .group,
                .on_keystroke = onKeystroke,
            },
            .year = year,
            .month = monthOf(month),
            .selected_day = 1,
        };
    }

    // ── Signal binding ────────────────────────────────────────────────────────────────────────────

    pub fn bindDay(self: *Calendar, sig: *Signal(u8)) error{TooManySubscribers}!void {
        try bindOptional(u8, &self.day_sig, &self.control, sig, .visual);
        self.selected_day = fieldDay(sig.get());
    }

    pub fn unbindDay(self: *Calendar) void {
        if (self.day_sig) |sg| self.selected_day = fieldDay(sg.get());
        unbindOptional(u8, &self.day_sig, null, &self.control);
    }

    /// A day as the signal / C ABI states it (0 = none) to the stored form.
    fn fieldDay(d: u8) ?u5 {
        return if (d == 0) null else @intCast(@min(d, 31));
    }

    /// Current effective selected day (reads through signal if bound), clamped to the month's length so
    /// a day signal written past it (250, say) never reaches the grid, the keys or the semantic value.
    /// 0 = no selection.
    pub fn currentDay(self: *const Calendar) u8 {
        return @min(self.rawDay(), daysIn(self.year, self.month));
    }

    /// The stored day, unclamped (the bound signal's when bound): what month navigation compares to the
    /// new month's length so it can write the clamped day back.
    pub fn rawDay(self: *const Calendar) u8 {
        return if (self.day_sig) |s| s.get() else self.selected_day orelse 0;
    }

    /// Show `year`/`month`, keeping the selected day inside it: a day past the new month's length is
    /// clamped and written back (to a bound signal too), so the app never sees a day the month lacks. A
    /// year or month outside the grid's range is ignored. Remeasures: the weekday offset moved.
    pub fn showMonth(self: *Calendar, year: u16, month: Month) void {
        if (year < 1 or year > 9999) return;
        self.year = year;
        self.month = month;
        const max = daysIn(year, month);
        if (self.rawDay() > max) self.setDay(max); // raw, not the read-clamped day: write it back
        self.control.invalidate(.measure);
    }

    /// Set the selected day. Clamps to valid range [0, daysInMonth]. Fires signal if bound.
    pub fn setDay(self: *Calendar, d: u8) void {
        const max = daysIn(self.year, self.month);
        const clamped: u8 = if (d == 0) 0 else @min(d, max);
        self.selected_day = fieldDay(clamped);
        if (self.day_sig) |s| s.set(clamped);
        self.control.invalidate(.visual);
    }

    // ── vtable ────────────────────────────────────────────────────────────────────────────────────

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        _ = c;
        if (avail.h == 0 or avail.w == 0) return .{ .w = 0, .h = 0 };
        return .{
            .w = @min(naturalW(ctx), avail.w),
            .h = @min(ctx.nativeLinesH(CAL_ROWS, avail.h), avail.h),
        };
    }

    /// The grid's width in the context's unit: seven day columns of `"dd "` plus the field's inset on both
    /// sides (the native paint's `inner_w / 7` columns). The cell grid is `CAL_MIN_W`: the last column has no
    /// trailing space.
    pub fn naturalW(ctx: core.LayoutContext) u16 {
        if (ctx.pixel == null) return 7 *| ctx.textWidth("88 ") -| ctx.textWidth(" ");
        return 7 *| ctx.textWidth("88 ") +| 2 *| ctx.fieldInset();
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

        const first_dow = weekdayOfFirst(self.year, self.month);
        const days = daysIn(self.year, self.month);
        const sel = self.currentDay();

        var day: u8 = 1;
        var grid_row: u16 = 1; // row 0 is the header
        var col: u8 = first_dow; // 0 = Su … 6 = Sa

        while (day <= days) {
            if (grid_row >= CAL_ROWS or grid_row >= r.h) break;
            // Each column occupies 2 chars at offset col*3 (col 0..5: 3-wide with trailing space;
            // col 6: 2-wide, no trailing space needed because it's the last column).
            while (col < 7 and day <= days) {
                const cell_x: u16 = r.x +| (@as(u16, col) *| 3);
                if (cell_x +| 2 > end_x) break; // not enough room
                var buf: [2]u8 = undefined;
                const day_str = std.mem.print(&buf, "{d:>2}", .{day}) catch "??";
                const color: Color = if (sel != 0 and day == sel) accent else base;
                _ = render.drawText(s, cell_x, r.y +| grid_row, cell_x +| 2, day_str, color);
                col += 1;
                day += 1;
            }
            col = 0;
            grid_row += 1;
        }
    }

    /// Pixel-paint vtable body (Projection 2) — the native month grid: a SUNKEN field, a header row (the
    /// `Su Mo … Sa` weekday labels in the border token), the day numbers laid out in a 7-column grid, and
    /// the selected day inked as an accent-filled highlight cell. No-op fallback when not engaged.
    fn paintFn(c: *const Control, painter_opaque: *anyopaque, rect: Rect, theme: *const Theme) void {
        const self: *const Calendar = @fieldParentPtr("control", c);
        const pc = pixel_surface.beginPaint(c, painter_opaque, rect, theme) orelse return;
        const painter = pc.painter;
        const m = pc.m;
        const r = pc.r;

        // 1) Recessed field + the sunken frame (the calendar reads as an input-field-like grid).
        const bg_rgba = painter.resolveColor(theme.color(.bg), true);
        painter.fillRect(r, bg_rgba);
        const bevel = painter.bevelPairPx(theme, .raised);
        const lit_c = bevel.light;
        const dark_c = bevel.dark; // calculated shadow
        painter.sunkenFrame(r, lit_c, dark_c, m.bevel_width);

        const pad = @as(u32, m.bevel_width) +| @as(u32, m.control_pad);
        const lh = @as(u32, painter.ps.metrics.line_height);
        const x0 = r.x +| pad;
        const inner_w = r.w -| (2 *| pad);
        const col_w: u32 = inner_w / 7; // 7 weekday columns across the inner field
        if (col_w == 0) return;

        // 2) Header row — the weekday labels in the border token.
        const border_rgba = painter.resolveColor(theme.color(.border), false);
        const labels = [_][]const u8{ "Su", "Mo", "Tu", "We", "Th", "Fr", "Sa" };
        const y0 = r.y +| pad;
        for (labels, 0..) |lbl, ci| {
            painter.drawText(x0 +| @as(u32, @intCast(ci)) *| col_w, y0, lbl, border_rgba, bg_rgba);
        }

        // 3) Day cells, one grid row below the header. The selected day inks an accent-filled highlight.
        const base: Color = if (self.fg == .default) theme.color(.fg) else self.fg;
        const base_rgba = painter.resolveColor(base, false);
        const accent_rgba = painter.resolveColor(theme.color(.accent), true);
        const sel_text = painter.resolveColor(theme.color(.bg), false);
        const first_dow = weekdayOfFirst(self.year, self.month);
        const days = daysIn(self.year, self.month);
        const sel = self.currentDay();

        var day: u8 = 1;
        var grid_row: u16 = 1;
        var col: u8 = first_dow;
        const inner_bottom = r.y +| r.h -| pad;
        while (day <= days) {
            const cy = y0 +| @as(u32, grid_row) *| lh;
            if (cy +| lh > inner_bottom) break;
            while (col < 7 and day <= days) {
                const cx = x0 +| @as(u32, col) *| col_w;
                var buf: [2]u8 = undefined;
                const day_str = std.mem.print(&buf, "{d:>2}", .{day}) catch "??";
                if (sel != 0 and day == sel) {
                    // Accent-filled highlight cell behind the day number.
                    painter.fillRect(.{ .x = cx, .y = cy, .w = col_w, .h = lh }, accent_rgba);
                    painter.drawText(cx, cy, day_str, sel_text, accent_rgba);
                } else {
                    painter.drawText(cx, cy, day_str, base_rgba, bg_rgba);
                }
                col += 1;
                day += 1;
            }
            col = 0;
            grid_row += 1;
        }
    }

    /// The semantic model's typed-value property (01M28M28Q, Scott 2026-09-11: "Calendar can expose a
    /// Selected property as a datetime... it doesn't need subcontrols exposed"). Reads `currentDay()`
    /// LIVE — through the bound signal when one is bound — so a `setDay`/`sig.set` is visible to the
    /// very next projection walk with no render pass in between (the same "no stored copy to go stale"
    /// shape `state.focused`'s conjunction already uses). `day == 0` is Calendar's own "no selection"
    /// sentinel; a wire consumer sees `.none` rather than having to know that convention.
    fn semanticValueFn(c: *const Control) core.SemanticValue {
        const self: *const Calendar = @fieldParentPtr("control", c);
        const d = self.currentDay();
        if (d == 0) return .none;
        return .{ .date = .{ .year = self.year, .month = self.month, .day = d } };
    }

    fn onKeystroke(c: *Control, ks: Keystroke) bool {
        const self: *Calendar = @fieldParentPtr("control", c);
        const cur = self.currentDay();
        const max = daysIn(self.year, self.month);
        // No selection (day 0): any arrow selects the first day, the grid's first cell. Kept so the arrow is
        // not a dead key, and not declined, since the grid has days to walk.
        if (cur == 0) {
            if (!ks.isArrow()) return false;
            self.setDay(1);
            return true;
        }
        const ch = switch (ks) {
            .chord => |ch| ch,
            .text => return false,
        };
        switch (ch.key) {
            .arrow_right => { // Right → next day
                if (cur < max) {
                    self.setDay(cur + 1);
                }
                return true; // at the month's edge: kept, nothing moves
            },
            .arrow_left => { // Left → prev day
                if (cur > 1) {
                    self.setDay(cur - 1);
                }
                return true; // at the month's edge: kept, nothing moves
            },
            .arrow_down => { // Down → next week
                if (cur + 7 <= max) {
                    self.setDay(cur + 7);
                }
                return true; // at the month's edge: kept, nothing moves
            },
            .arrow_up => { // Up → prev week
                if (cur > 7) {
                    self.setDay(cur - 7);
                }
                return true; // at the month's edge: kept, nothing moves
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
    try testing.expectEqual(@as(u8, 0), weekdayOf1st(2025, 6)); // 2025-06-01 = Sunday
    try testing.expectEqual(@as(u8, 4), weekdayOf1st(2026, 1)); // 2026-01-01 = Thursday
    try testing.expectEqual(@as(u8, 1), weekdayOf1st(2024, 1)); // 2024-01-01 = Monday
}

test "Calendar: daysInMonth — 28/29/30/31 all correct" {
    try testing.expectEqual(@as(u8, 31), daysInMonth(2025, 1));
    try testing.expectEqual(@as(u8, 28), daysInMonth(2025, 2)); // not a leap year
    try testing.expectEqual(@as(u8, 29), daysInMonth(2024, 2)); // 2024 is a leap year
    try testing.expectEqual(@as(u8, 30), daysInMonth(2025, 4));
    try testing.expectEqual(@as(u8, 31), daysInMonth(2025, 12));
    try testing.expectEqual(@as(u8, 29), daysInMonth(2000, 2)); // divisible by 400 = leap
    try testing.expectEqual(@as(u8, 28), daysInMonth(1900, 2)); // divisible by 100, not 400 = not leap
}

test "Calendar: isLeap" {
    try testing.expect(isLeap(2000)); // div 400
    try testing.expect(!isLeap(1900)); // div 100, not 400
    try testing.expect(isLeap(2024)); // div 4, not 100
    try testing.expect(!isLeap(2025)); // not div 4
}

test "Calendar: init defaults" {
    const cal = try Calendar.init(2025, 6);
    try testing.expectEqual(@as(u16, 2025), cal.year);
    try testing.expectEqual(Month.jun, cal.month);
    try testing.expectEqual(@as(?u5, 1), cal.selected_day);
    try testing.expectEqual(core.Role.group, cal.control.role);
    try testing.expect(cal.control.on_keystroke != null);
    try testing.expect(cal.control.vtable.widget == null);
}

test "Calendar: measure clamps to avail; zero avail → zero size" {
    var cal = try Calendar.init(2025, 6);
    const d = cal.control.measure(.{ .w = 80, .h = 40 }, core.layout.cell);
    try testing.expectEqual(CAL_MIN_W, d.w);
    try testing.expectEqual(CAL_ROWS, d.h);
    const z = cal.control.measure(.{ .w = 0, .h = 0 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 0), z.w);
    try testing.expectEqual(@as(u16, 0), z.h);
}

test "Calendar: setDay clamps to daysInMonth; 0 is a valid no-selection value" {
    var cal = try Calendar.init(2025, 2); // February 2025 = 28 days
    cal.setDay(99);
    try testing.expectEqual(@as(u8, 28), cal.currentDay());
    cal.setDay(0);
    try testing.expectEqual(@as(u8, 0), cal.currentDay());
    cal.setDay(15);
    try testing.expectEqual(@as(u8, 15), cal.currentDay());
}

test "Calendar: arrow keys move selection; the month edge keeps the arrow (no wrap)" {
    var cal = try Calendar.init(2026, 1); // January 2026 = 31 days
    cal.setDay(5);
    try testing.expect(cal.control.keystroke(Keystroke.key(.arrow_right))); // Right → 6
    try testing.expectEqual(@as(u8, 6), cal.currentDay());
    try testing.expect(cal.control.keystroke(Keystroke.key(.arrow_left))); // Left → 5
    try testing.expectEqual(@as(u8, 5), cal.currentDay());
    try testing.expect(cal.control.keystroke(Keystroke.key(.arrow_down))); // Down → 12
    try testing.expectEqual(@as(u8, 12), cal.currentDay());
    try testing.expect(cal.control.keystroke(Keystroke.key(.arrow_up))); // Up → 5
    try testing.expectEqual(@as(u8, 5), cal.currentDay());
    // boundary cases
    cal.setDay(1);
    try testing.expect(cal.control.keystroke(Keystroke.key(.arrow_left))); // Left at day 1: kept, no move
    try testing.expectEqual(@as(u8, 1), cal.currentDay());
    try testing.expect(cal.control.keystroke(Keystroke.key(.arrow_up))); // Up from day 1 would leave the month
    try testing.expectEqual(@as(u8, 1), cal.currentDay());
    cal.setDay(31);
    try testing.expect(cal.control.keystroke(Keystroke.key(.arrow_right))); // Right at day 31: kept, no move
    try testing.expectEqual(@as(u8, 31), cal.currentDay());
    try testing.expect(cal.control.keystroke(Keystroke.key(.arrow_down))); // Down from day 31 would leave the month
    try testing.expectEqual(@as(u8, 31), cal.currentDay());
    // other keys not consumed
    try testing.expect(!cal.control.keystroke(Keystroke.char('x')));
}

test "Calendar: with no selection (day 0) every arrow selects the month's first day, never a dead key" {
    for ([_]Keystroke{ Keystroke.key(.arrow_left), Keystroke.key(.arrow_right), Keystroke.key(.arrow_up), Keystroke.key(.arrow_down) }) |k| {
        var cal = try Calendar.init(2026, 1);
        cal.setDay(0);
        try testing.expect(cal.control.keystroke(k));
        try testing.expectEqual(@as(u8, 1), cal.currentDay());
    }
}

test "Calendar: signal binding drives selectedDay + invalidates; unbind stops it" {
    var sig = Signal(u8).init(10);
    var cal = try Calendar.init(2025, 6);
    try cal.bindDay(&sig);
    cal.control.needs_render = false;
    sig.set(15);
    try testing.expect(cal.control.needs_render);
    try testing.expectEqual(@as(u8, 15), cal.currentDay());
    cal.unbindDay();
    cal.control.needs_render = false;
    sig.set(20);
    try testing.expect(!cal.control.needs_render); // unbound — no invalidate
}

test "Calendar: semanticValue publishes the current day, and setDay/signal-set is visible with NO render pass in between" {
    var cal = try Calendar.init(2025, 6);
    cal.setDay(3);
    // Direct vtable call — no measure/arrange/render anywhere in this test — the change-notification
    // requirement: the property reads through to the CURRENT value, not a copy synced at render.
    try testing.expectEqual(
        core.SemanticValue{ .date = .{ .year = 2025, .month = .jun, .day = 3 } },
        cal.control.vtable.semanticValue.?(&cal.control),
    );
    cal.setDay(17);
    try testing.expectEqual(
        core.SemanticValue{ .date = .{ .year = 2025, .month = .jun, .day = 17 } },
        cal.control.vtable.semanticValue.?(&cal.control),
    );

    // The same holds through a bound signal (the DatePicker/data-bound path, not just a direct setDay).
    var sig = Signal(u8).init(1);
    var bound = try Calendar.init(2025, 6);
    try bound.bindDay(&sig);
    sig.set(9);
    try testing.expectEqual(
        core.SemanticValue{ .date = .{ .year = 2025, .month = .jun, .day = 9 } },
        bound.control.vtable.semanticValue.?(&bound.control),
    );

    // No selection (day 0) ⇒ `.none`, Calendar's own sentinel translated so a reader never has to know it.
    cal.setDay(0);
    try testing.expectEqual(core.SemanticValue.none, cal.control.vtable.semanticValue.?(&cal.control));
}

test "Calendar: header row renders 'Su' at x=0 (ascii7 — glyphs don't affect ASCII text)" {
    var cal = try Calendar.init(2025, 6);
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
    var cal = try Calendar.init(2025, 6);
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
    var cal = try Calendar.init(2026, 1);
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
    var cal = try Calendar.init(2025, 6); // June 2025, first_dow=0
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

// ── native pixel paint — the sunken month grid + header + selected-day highlight (Projection 2) ─────
const PixelSurface = pixel_surface.PixelSurface;
const Rgba = pixel_surface.Rgba;
const palette = pixel_surface.default_palette;
const paletteIndex = pixel_surface.paletteIndex;

const native_test_theme = core.Theme{
    .bg = .black,
    .fg = .green,
    .accent = .yellow,
    .danger = .red,
    .hover = .cyan,
    .border = .blue,
    .bevel_light = .cyan,
    .bevel_dark = .red,
    .pixel = .{},
};
fn rgbaOf(col: Color, is_bg: bool) Rgba {
    return palette[paletteIndex(col, is_bg)];
}

test "Calendar native paint: a sunken frame + an accent-filled selected-day highlight (defining features)" {
    var cal = try Calendar.init(2025, 6); // June 2025, first_dow = 0 (Sunday)
    cal.setDay(1); // select day 1
    cal.control.native_paint = true;
    cal.control.rect = .{ .x = 0, .y = 0, .w = 160, .h = 120 };
    var ps = try PixelSurface.init(testing.allocator, 160, 120);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 160, .h = 120 });
    cal.control.paint(&painter, cal.control.rect, &native_test_theme);
    // Sunken frame: top-left band reads bevel_dark (shadow); bottom-right reads bevel_light (lit).
    const lit = rgbaOf(.cyan, false); // bevel_light
    try testing.expectEqual(pixel_surface.shade(lit, pixel_surface.bevel_shadow_pct), ps.get(0, 0)); // sunken top-left = calculated shadow
    try testing.expectEqual(lit, ps.get(159, 119)); // sunken bottom-right = lit
    // The selected-day highlight inks accent (yellow) somewhere in the day-grid region.
    const accent = rgbaOf(.yellow, true);
    var found = false;
    var y: u32 = 0;
    while (y < 120 and !found) : (y += 1) {
        var x: u32 = 0;
        while (x < 160) : (x += 1) {
            if (ps.get(x, y) == accent) {
                found = true;
                break;
            }
        }
    }
    try testing.expect(found);
}

test "Calendar native paint: a cell-only theme does NOT engage (no crash; surface stays zero)" {
    var cal = try Calendar.init(2025, 6);
    cal.control.native_paint = true;
    cal.control.rect = .{ .x = 0, .y = 0, .w = 160, .h = 120 };
    const cell_only = core.Theme{
        .bg = .black,
        .fg = .green,
        .accent = .yellow,
        .danger = .red,
        .hover = .cyan,
        .border = .green,
        .bevel_light = .white,
        .bevel_dark = .black, // .pixel = null
    };
    try testing.expect(!cal.control.paintEngages(&cell_only));
    var ps = try PixelSurface.init(testing.allocator, 160, 120);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 160, .h = 120 });
    cal.control.paint(&painter, cal.control.rect, &cell_only); // must not crash
    for (ps.pixels) |p| try testing.expectEqual(@as(Rgba, 0), p);
}

test "Calendar native paint: the CELL render is UNCHANGED by the paint slot (dual-mode invariant)" {
    var cal = try Calendar.init(2025, 6); // native_paint = false (default)
    cal.setDay(1);
    _ = cal.control.measure(.{ .w = 24, .h = 8 }, core.layout.cell);
    cal.control.arrange(.{ .x = 0, .y = 0, .w = 24, .h = 8 });
    var s = try Surface.init(testing.allocator, 24, 8);
    defer s.deinit(testing.allocator);
    cal.control.render(&s);
    try testing.expectEqualStrings("S", s.at(0, 0).glyph()); // header 'Su' unchanged
    try testing.expectEqual(core.Color.yellow, s.at(0, 1).fg); // day 1 still accent
}

test "Calendar: private-use text is not a key; a modified arrow steps as the plain arrow" {
    var cal = try Calendar.init(2026, 1);
    cal.setDay(5);
    try testing.expect(!cal.control.keystroke(Keystroke.char(0xF005)));
    try testing.expectEqual(@as(u8, 5), cal.currentDay());
    try testing.expect(cal.control.keystroke(Keystroke.with(.arrow_right, .{ .ctrl = true })));
    try testing.expectEqual(@as(u8, 6), cal.currentDay());
}

test "Calendar: init refuses a month outside 1..12 and a year outside 1..9999" {
    try testing.expectError(error.InvalidDate, Calendar.init(2026, 0));
    try testing.expectError(error.InvalidDate, Calendar.init(2026, 13));
    try testing.expectError(error.InvalidDate, Calendar.init(0, 1));
    try testing.expectError(error.InvalidDate, Calendar.init(10000, 1));
    try testing.expectError(error.InvalidDate, Calendar.init(40000, 1));
    _ = try Calendar.init(1, 1);
    _ = try Calendar.init(9999, 12);
}

test "Calendar: a bound day signal past the month's length reads as its last day; Down does not panic" {
    var cal = try Calendar.init(2026, 1); // 31 days
    var sig = Signal(u8).init(250);
    try cal.bindDay(&sig);
    try testing.expectEqual(@as(u8, 31), cal.currentDay());
    try testing.expect(cal.control.keystroke(Keystroke.key(.arrow_down))); // 31 + 7 would overflow u8 at 250
    try testing.expectEqual(@as(u8, 31), cal.currentDay());
    const sv = cal.control.vtable.semanticValue.?(&cal.control);
    try testing.expectEqual(@as(u8, 31), sv.date.day);
    // a render with the wild value stays in the grid
    cal.control.rect = .{ .x = 0, .y = 0, .w = 20, .h = 8 };
    var s = try Surface.init(testing.allocator, 20, 8);
    defer s.deinit(testing.allocator);
    cal.control.render(&s);
}

test "Calendar: daysInMonth takes its lengths from std (28/29/30/31) and refuses nothing it accepts" {
    for (1..13) |m| {
        try testing.expectEqual(@as(u8, std.time.epoch.getDaysInMonth(2024, @fromBackingInt(@intCast(m)))), daysInMonth(2024, @intCast(m)));
    }
    try testing.expectEqual(@as(u8, 29), daysInMonth(2024, 2));
    try testing.expectEqual(@as(u8, 28), daysInMonth(2100, 2));
}

test "Calendar native: measure under the native context holds the 8 line grid it paints (01M970B8H)" {
    var cal = try Calendar.init(2025, 6);
    cal.setDay(30);
    const pm = core.PixelMetrics{};
    const ctx = pixel_surface.layoutContextNative(pixel_surface.font8x8_metrics, &pm);
    const d = cal.control.measure(.{ .w = 400, .h = 400 }, ctx);
    try testing.expect(d.h >= CAL_ROWS * ctx.line_height);
    try testing.expectEqual(ctx.nativeLinesH(CAL_ROWS, 400), d.h);
    try testing.expect(d.w >= 7 * ctx.textWidth("88") + 2 * ctx.fieldInset());
    cal.control.arrange(.{ .x = 0, .y = 0, .w = d.w, .h = d.h });
    cal.control.native_paint = true;
    var ps = try PixelSurface.init(testing.allocator, d.w, d.h);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = d.w, .h = d.h });
    cal.control.paint(&painter, cal.control.rect, &native_test_theme);
    // June 2025 starts on a Sunday: day 30 is on grid row 5 (header row 0), and the selected highlight, painted
    // only when the grid row fits inside the field, is there.
    const accent = rgbaOf(.yellow, true);
    var found = false;
    for (ps.pixels) |p| {
        if (p == accent) found = true;
    }
    try testing.expect(found);
    // The cell look is unchanged.
    cal.control.invalidate(.measure);
    const cd = cal.control.measure(.{ .w = 80, .h = 20 }, core.layout.cell);
    try testing.expectEqual(CAL_MIN_W, cd.w);
    try testing.expectEqual(CAL_ROWS, cd.h);
}
