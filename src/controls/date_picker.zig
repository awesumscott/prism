//! `DatePicker` — a field showing the selected date as `YYYY-MM-DD` with an embedded `Calendar`.
//!
//! In cell v1 the picker is always visible — it renders a header row (`YYYY-MM-DD` + optional
//! month nav arrows `< >`) followed immediately by the calendar grid below. There is no fly-out
//! or expand toggle; the layout is permanently open. An `expanded` flag at a higher level can
//! gate the whole control's visibility (future overlay concern).
//!
//! Navigation: Left/Right/Up/Down keys delegate to the embedded Calendar. `[` / `]` advance
//! month −1 / +1, rolling the year. The selected day is clamped to the new month's length.
//!
//! **Semantic face**: `role = .field`, focusable.
//! **Composite layout**: 1 header row + CAL_ROWS rows from the Calendar. Width = CAL_MIN_W.

const std = @import("std");
const core = @import("../core/core.zig");
const render = @import("../render/render.zig");
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;
const Calendar = @import("calendar.zig").Calendar;
const CAL_MIN_W = @import("calendar.zig").CAL_MIN_W;
const CAL_ROWS = @import("calendar.zig").CAL_ROWS;
const daysInMonth = @import("calendar.zig").daysInMonth;

/// Total height: 1 header row + calendar rows.
pub const DATE_PICKER_H: u16 = 1 + CAL_ROWS;

pub const DatePicker = struct {
    // ── fields (ALL fields must precede declarations in Zig) ──────────────────────────────────────
    control: Control,
    /// The embedded calendar. Owned by the DatePicker; positioned below the header row.
    calendar: Calendar,
    /// Per-instance foreground override. `.default` ⇒ theme fg.
    fg: Color = .default,
    /// Mutable slot for the children() return slice — points to `self.calendar.control`.
    _cal_child: *Control = undefined,

    // ── declarations ──────────────────────────────────────────────────────────────────────────────

    const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = arrangeFn,
        .render = renderFn,
        .children = childrenFn,
        // widget = null — composite cell control
    };

    pub fn init(year: u16, month: u8, day: u8) DatePicker {
        var dp = DatePicker{
            .control = .{
                .vtable = &vtable,
                .role = .field,
                .on_key = onKey,
            },
            .calendar = Calendar.init(year, month),
            ._cal_child = undefined, // will be set on first children() call
        };
        dp.calendar.setDay(day);
        return dp;
    }

    // ── accessors ─────────────────────────────────────────────────────────────────────────────────

    pub fn getYear(self: *const DatePicker) u16 { return self.calendar.year; }
    pub fn getMonth(self: *const DatePicker) u8  { return self.calendar.month; }
    pub fn getDay(self: *const DatePicker) u8    { return self.calendar.currentDay(); }

    /// Navigate to a different month (+1 or -1). Rolls the year. Clamps day to new month length.
    pub fn advanceMonth(self: *DatePicker, delta: i8) void {
        var m: i16 = @as(i16, self.calendar.month) + delta;
        var y: i16 = @as(i16, @intCast(self.calendar.year));
        if (m < 1) { m += 12; y -= 1; }
        if (m > 12) { m -= 12; y += 1; }
        if (y < 1 or y > 9999) return;
        self.calendar.year = @intCast(y);
        self.calendar.month = @intCast(m);
        // Clamp day to new month's length
        const max = daysInMonth(self.calendar.year, self.calendar.month);
        if (self.calendar.currentDay() > max) self.calendar.setDay(max);
        self.control.invalidate(.measure);
    }

    // ── vtable ────────────────────────────────────────────────────────────────────────────────────

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *DatePicker = @fieldParentPtr("control", c);
        if (avail.w == 0 or avail.h == 0) return .{ .w = 0, .h = 0 };
        _ = self.calendar.control.measure(avail, ctx);
        return .{
            .w = @min(CAL_MIN_W, avail.w),
            .h = @min(DATE_PICKER_H, avail.h),
        };
    }

    fn arrangeFn(c: *Control, final: Rect) void {
        const self: *DatePicker = @fieldParentPtr("control", c);
        const cal_y = final.y +| 1;
        const cal_h: u16 = if (final.h > 1) final.h - 1 else 0;
        self.calendar.control.arrange(.{
            .x = final.x,
            .y = cal_y,
            .w = final.w,
            .h = cal_h,
        });
    }

    fn renderFn(c: *const Control, s: *Surface) void {
        const self: *const DatePicker = @fieldParentPtr("control", c);
        const r = c.rect;
        if (r.w == 0 or r.h == 0) return;
        const end_x = r.x +| r.w;
        const base: Color = if (self.fg == .default) s.theme.color(.fg) else self.fg;
        const accent = s.theme.color(.accent);
        const border = s.theme.color(.border);

        // Header row: "YYYY-MM-DD" in accent if focused, fg otherwise
        const hdr_col: Color = if (c.sem_state.focused) accent else base;
        var buf: [10]u8 = undefined;
        const date_str = std.fmt.bufPrint(&buf, "{d:0>4}-{d:0>2}-{d:0>2}", .{
            self.calendar.year,
            self.calendar.month,
            self.calendar.currentDay(),
        }) catch "????-??-??";
        _ = render.drawText(s, r.x, r.y, end_x, date_str, hdr_col);
        // Month nav arrows at the right end of the header if there's room
        if (end_x >= r.x + 14) {
            _ = render.drawText(s, end_x - 4, r.y, end_x, " < >", border);
        }

        // Calendar below
        if (r.h >= 2) {
            self.calendar.control.render(s);
        }
    }

    fn childrenFn(c: *const Control) []const *Control {
        // We need a mutable slot to store the pointer; use @constCast to get self.
        const self: *DatePicker = @constCast(@as(*const DatePicker, @fieldParentPtr("control", c)));
        self._cal_child = &self.calendar.control;
        return (&self._cal_child)[0..1];
    }

    fn onKey(c: *Control, key: u21) bool {
        const self: *DatePicker = @fieldParentPtr("control", c);
        switch (key) {
            '[', ',' => { self.advanceMonth(-1); return true; },
            ']', '.' => { self.advanceMonth(1);  return true; },
            0xF002, 0xF003, 0xF004, 0xF005 => {
                return self.calendar.control.on_key.?(&self.calendar.control, key);
            },
            else => return false,
        }
    }
};

// ── tests ─────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

test "DatePicker: init sets year/month/day" {
    const dp = DatePicker.init(2025, 6, 15);
    try testing.expectEqual(@as(u16, 2025), dp.getYear());
    try testing.expectEqual(@as(u8, 6), dp.getMonth());
    try testing.expectEqual(@as(u8, 15), dp.getDay());
    try testing.expectEqual(core.Role.field, dp.control.role);
    try testing.expect(dp.control.on_key != null);
    try testing.expect(dp.control.vtable.widget == null);
}

test "DatePicker: measure returns CAL_MIN_W x DATE_PICKER_H when avail is large" {
    var dp = DatePicker.init(2025, 6, 1);
    const d = dp.control.measure(.{ .w = 80, .h = 40 }, core.layout.cell);
    try testing.expectEqual(CAL_MIN_W, d.w);
    try testing.expectEqual(DATE_PICKER_H, d.h);
}

test "DatePicker: measure returns zero for zero avail" {
    var dp = DatePicker.init(2025, 1, 1);
    const d = dp.control.measure(.{ .w = 0, .h = 0 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 0), d.w);
    try testing.expectEqual(@as(u16, 0), d.h);
}

test "DatePicker: advanceMonth increments month, rolls year" {
    var dp = DatePicker.init(2025, 12, 15);
    dp.advanceMonth(1); // December → January next year
    try testing.expectEqual(@as(u16, 2026), dp.getYear());
    try testing.expectEqual(@as(u8, 1), dp.getMonth());
    try testing.expectEqual(@as(u8, 15), dp.getDay()); // day unchanged (Jan has 31 days)

    dp.advanceMonth(-1); // back to December 2025
    try testing.expectEqual(@as(u16, 2025), dp.getYear());
    try testing.expectEqual(@as(u8, 12), dp.getMonth());
}

test "DatePicker: advanceMonth clamps day to new month length" {
    var dp = DatePicker.init(2025, 1, 31);
    dp.advanceMonth(1); // January (31) → February (28 in 2025)
    try testing.expectEqual(@as(u8, 2), dp.getMonth());
    try testing.expectEqual(@as(u8, 28), dp.getDay()); // clamped
}

test "DatePicker: bracket keys navigate months; arrow keys delegate to calendar" {
    var dp = DatePicker.init(2025, 6, 10);
    try testing.expect(dp.control.on_key.?(&dp.control, ']')); // next month
    try testing.expectEqual(@as(u8, 7), dp.getMonth());
    try testing.expect(dp.control.on_key.?(&dp.control, '[')); // prev month
    try testing.expectEqual(@as(u8, 6), dp.getMonth());
    // Arrow key (Right) delegated to calendar
    const old_day = dp.getDay();
    try testing.expect(dp.control.on_key.?(&dp.control, 0xF005)); // Right → next day
    try testing.expectEqual(old_day + 1, dp.getDay());
    // Other keys not consumed
    try testing.expect(!dp.control.on_key.?(&dp.control, 'z'));
}

test "DatePicker: header row renders YYYY-MM-DD" {
    var dp = DatePicker.init(2025, 6, 15);
    _ = dp.control.measure(.{ .w = 24, .h = DATE_PICKER_H }, core.layout.cell);
    dp.control.arrange(.{ .x = 0, .y = 0, .w = 24, .h = DATE_PICKER_H });
    var s = try Surface.init(testing.allocator, 24, DATE_PICKER_H);
    defer s.deinit(testing.allocator);
    dp.control.render(&s);
    // "2025-06-15" at row 0
    try testing.expectEqualStrings("2", s.at(0, 0).glyph());
    try testing.expectEqualStrings("0", s.at(1, 0).glyph());
    try testing.expectEqualStrings("2", s.at(2, 0).glyph());
    try testing.expectEqualStrings("5", s.at(3, 0).glyph());
    try testing.expectEqualStrings("-", s.at(4, 0).glyph());
    try testing.expectEqualStrings("0", s.at(5, 0).glyph());
    try testing.expectEqualStrings("6", s.at(6, 0).glyph());
    try testing.expectEqualStrings("-", s.at(7, 0).glyph());
    try testing.expectEqualStrings("1", s.at(8, 0).glyph());
    try testing.expectEqualStrings("5", s.at(9, 0).glyph());
}

test "DatePicker: calendar header 'Su' renders at row 1" {
    var dp = DatePicker.init(2025, 6, 1);
    _ = dp.control.measure(.{ .w = 24, .h = DATE_PICKER_H }, core.layout.cell);
    dp.control.arrange(.{ .x = 0, .y = 0, .w = 24, .h = DATE_PICKER_H });
    var s = try Surface.init(testing.allocator, 24, DATE_PICKER_H);
    defer s.deinit(testing.allocator);
    dp.control.render(&s);
    // Calendar header "Su" is at row 1 (header row is row 0)
    try testing.expectEqualStrings("S", s.at(0, 1).glyph());
    try testing.expectEqualStrings("u", s.at(1, 1).glyph());
}

test "DatePicker: children() returns the embedded calendar control" {
    var dp = DatePicker.init(2025, 6, 1);
    const ch = dp.control.vtable.children(&dp.control);
    try testing.expectEqual(@as(usize, 1), ch.len);
    try testing.expectEqual(&dp.calendar.control, ch[0]);
}
