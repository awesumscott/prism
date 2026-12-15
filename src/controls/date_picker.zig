//! `DatePicker` — a field showing the selected date as `YYYY-MM-DD` with an embedded `Calendar`.
//!
//! In cell v1 the picker is always visible — it renders a header row (`YYYY-MM-DD` + optional
//! month nav arrows `< >`) followed immediately by the calendar grid below. There is no fly-out
//! or expand toggle; the layout is permanently open. An `expanded` flag at a higher level can
//! gate the whole control's visibility (future overlay concern).
//!
//! `init(year, month, day)` is `error.InvalidDate` unless the date exists (proleptic Gregorian, year 1..9999,
//! day 0 (no selection) or 1..days in the month).
//!
//! `allow_none` (default off): the user may clear the date (Delete / Backspace; a native picker shows its own "none" box); the semantic value is
//! `.none` while cleared. Without it a day-0 model is a month with nothing picked and the keys do nothing.
//!
//! Navigation: Left/Right/Up/Down keys delegate to the embedded Calendar. `[` / `]` call
//! `advanceMonth(.prev / .next)`, rolling the year (it stops at January of year 1 and December of year
//! 9999). The selected day is clamped to the new month's length and written back to a bound signal. The
//! month is std's `Month` (`getMonth`, `Calendar.month`, `SemanticValue.date.month`).
//!
//! **Semantic face**: `role = .field`, focusable.
//! **Composite layout**: one native-control-high header field + the Calendar's CAL_ROWS lines below it. Width = the Calendar's.
//! Measure stores the header's height (`_header_h`); arrange puts the Calendar below it and the native paint
//! draws the field at exactly that height, whatever font the painter holds.

const std = @import("std");
const core = @import("../core/core.zig");
const Keystroke = core.Keystroke;
const render = @import("../render/render.zig");
const pixel_surface = render.pixel_surface;
const pxt = pixel_surface.testing;
const PixelPainter = pixel_surface.PixelPainter;
const PixelRect = pixel_surface.PixelRect;
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;
const Theme = core.Theme;
const Calendar = @import("calendar.zig").Calendar;
const Signal = @import("../reactivity/reactivity.zig").Signal;
const CAL_MIN_W = @import("calendar.zig").CAL_MIN_W;
const CAL_ROWS = @import("calendar.zig").CAL_ROWS;
const daysInMonth = @import("calendar.zig").daysInMonth;
const validMonth = @import("calendar.zig").validMonth;
const DateError = @import("calendar.zig").DateError;
const Month = @import("calendar.zig").Month;

/// Total height: 1 header row + calendar rows.
pub const DATE_PICKER_H: u16 = 1 + CAL_ROWS;

pub const DatePicker = struct {
    // ── fields (ALL fields must precede declarations in Zig) ──────────────────────────────────────
    control: Control,
    /// The embedded calendar. Owned by the DatePicker; positioned below the header row.
    calendar: Calendar,
    /// The `children()` return slice's backing: `childrenFn` points it at `self.calendar.control` on every
    /// call (at the walked address, so a value move cannot leave it stale).
    _cal_kids: [1]*Control = undefined,
    /// The header field's height as measured (`nativeControlH`): where the calendar starts. Written by measure.
    _header_h: u16 = 1,
    /// Whether "no date" is a value the user can choose: Delete or Backspace clears the day (a native picker shows its own "none" box), and the
    /// semantic value is `.none` while cleared. Off (the default), a model whose day is 0 shows as a Calendar does (a native picker shows the month's 1st,
    /// writing nothing back until the user picks) and the keys do nothing.
    allow_none: bool = false,

    // ── declarations ──────────────────────────────────────────────────────────────────────────────

    const vtable = Control.VTable{
        .measure = measureFn,
        .arrange = arrangeFn,
        .render = renderFn,
        .children = childrenFn,
        .paint = paintFn,
        .semanticValue = semanticValueFn,
        // `.datepicker`: realized by a target that maps it, else an island drawn by this control's own `render` / `paint`.
        .native = .{ .widget = widgetFn },
    };

    /// The picker's current value as a typed property on ITS OWN node (Scott's 01M28M28Q ruling: a
    /// control exposes its current value on its own node; sub-controls are implementation detail). A
    /// consumer reads the date off the DatePicker itself, never by knowing it embeds a Calendar. It is
    /// the embedded Calendar's date, read live through the Calendar's own accessor so the two can never
    /// disagree (`.none` while no day is selected, as for a Calendar).
    fn semanticValueFn(c: *const Control) core.SemanticValue {
        const self: *const DatePicker = @fieldParentPtr("control", c);
        return self.calendar.control.vtable.semanticValue.?(&self.calendar.control);
    }

    fn widgetFn(c: *const Control) core.NativeWidget {
        const self: *const DatePicker = @fieldParentPtr("control", c);
        return .{ .payload = .{ .datepicker = .{ .year = self.calendar.year, .month = @backingInt(self.calendar.month), .day = self.calendar.currentDay(), .allow_none = self.allow_none } } };
    }

    /// A picker on `year`/`month` with `day` selected. `error.InvalidDate` unless the month is 1..12, the
    /// year 1..9999 (proleptic Gregorian) and the day 0 (no selection) or 1..`daysInMonth(year, month)`.
    pub fn init(year: u16, month: u8, day: u8) DateError!DatePicker {
        if (!validMonth(year, month) or day > daysInMonth(year, month)) return error.InvalidDate;
        var dp = DatePicker{
            .control = .{
                .vtable = &vtable,
                .role = .field,
                .on_keystroke = onKeystroke,
            },
            .calendar = try Calendar.init(year, month),
        };
        dp.calendar.setDay(day);
        return dp;
    }

    // ── accessors ─────────────────────────────────────────────────────────────────────────────────

    pub fn getYear(self: *const DatePicker) u16 {
        return self.calendar.year;
    }
    pub fn getMonth(self: *const DatePicker) Month {
        return self.calendar.month;
    }
    pub fn getDay(self: *const DatePicker) u8 {
        return self.calendar.currentDay();
    }

    /// Navigate one month. Rolls the year and clamps the selected day to the new month's length (written
    /// back, to a bound day signal too). Stays put at the ends of the grid (January of year 1, December of
    /// year 9999).
    pub fn advanceMonth(self: *DatePicker, dir: enum { prev, next }) void {
        // Months since year 0 as a count, in i32 (a year near the u16 limit must not overflow the sum).
        const delta: i32 = if (dir == .next) 1 else -1;
        const total: i32 = @as(i32, self.calendar.year) * 12 + (@as(i32, @backingInt(self.calendar.month)) - 1) + delta;
        const y = @divFloor(total, 12);
        if (y < 1 or y > 9999) return;
        const m: Month = @fromBackingInt(@intCast(@mod(total, 12) + 1));
        self.calendar.showMonth(@intCast(y), m);
        self.control.invalidate(.visual);
    }

    // ── vtable ────────────────────────────────────────────────────────────────────────────────────

    fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
        const self: *DatePicker = @fieldParentPtr("control", c);
        if (avail.w == 0 or avail.h == 0) return .{ .w = 0, .h = 0 };
        // A native date picker is one field at the size the OS gives it (`PixelMetrics.date_picker_min`, win32's `DTM_GETIDEALSIZE`): its
        // drop-down calendar is the control's own, so nothing sits below it.
        if (ctx.pixel) |m| if (m.date_picker_min) |mn| {
            self._header_h = @min(mn.h, avail.h);
            return .{ .w = @min(mn.w, avail.w), .h = self._header_h };
        };
        // The header field is one native control high; the calendar sits below it. Kept for arrange and paint.
        self._header_h = @min(ctx.nativeControlH(avail.h), avail.h);
        const cal = self.calendar.control.measure(.{ .w = avail.w, .h = avail.h -| self._header_h }, ctx);
        const field_w = if (ctx.pixel != null)
            2 *| ctx.fieldInset() +| ctx.textWidth("0000-00-00") +| @max(ctx.scrollbarThick(), self._header_h)
        else
            0;
        return .{
            .w = @min(@max(cal.w, field_w), avail.w),
            .h = @min(self._header_h +| cal.h, avail.h),
        };
    }

    fn arrangeFn(c: *Control, final: Rect) void {
        const self: *DatePicker = @fieldParentPtr("control", c);
        const cal_y = final.y +| self._header_h;
        const cal_h: u16 = final.h -| self._header_h;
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
        const base: Color = s.theme.ink(.{});
        const accent = s.theme.color(.accent);
        const border = s.theme.color(.border);

        // Header row: "YYYY-MM-DD" in accent if focused, fg otherwise
        const hdr_col: Color = if (c.focusLit(s.host_focused)) accent else base;
        var buf: [10]u8 = undefined;
        const date_str = std.mem.print(&buf, "{d:0>4}-{d:0>2}-{d:0>2}", .{
            self.calendar.year,
            @backingInt(self.calendar.month),
            self.calendar.currentDay(),
        }) catch "????-??-??";
        _ = render.drawText(s, r.x, r.y, end_x, date_str, hdr_col);
        // Month nav arrows at the right end of the header if there's room
        if (end_x >= r.x +| 14) {
            _ = render.drawText(s, end_x - 4, r.y, end_x, " < >", border);
        }

        // Calendar below
        if (r.h >= 2) {
            self.calendar.control.render(s);
        }
    }

    fn childrenFn(c: *Control) []const *Control {
        const self: *DatePicker = @fieldParentPtr("control", c);
        self._cal_kids[0] = &self.calendar.control;
        return self._cal_kids[0..1];
    }

    /// Pixel-paint vtable body (Projection 2) — the native combo-field look: a SUNKEN edit field across the
    /// top (header) line showing the formatted `YYYY-MM-DD`, with a small RAISED drop affordance (a ▼
    /// triangle drawn via `fillTriangle`) at the right. Draws ONLY the FIELD chrome — the embedded calendar
    /// recurses through the pixel dispatcher. No-op fallback when not engaged.
    fn paintFn(c: *const Control, painter_opaque: *anyopaque, rect: Rect, theme: *const Theme) void {
        const self: *const DatePicker = @fieldParentPtr("control", c);
        const pc = pixel_surface.beginPaint(c, painter_opaque, rect, theme) orelse return;
        const painter = pc.painter;
        const m = pc.m;
        const r = pc.r;

        const field_h = @min(@as(u32, self._header_h), r.h); // measure's nativeControlH, the height arrange gave the calendar
        const split = pixel_surface.PixelPainter.dropSplit(.{ .x = r.x, .y = r.y, .w = r.w, .h = field_h }, m);

        // 1) Sunken recessed field (left) + 2) the raised drop button (right), ComboBox's own affordance.
        const inner = painter.sunkenField(split.field, theme, m, c.style.elevationOr(.recessed));
        const bg_rgba = painter.fill(theme, .bg);
        painter.dropAffordance(split.button, theme, m, painter.ink(theme, .fg));

        // 3) The formatted date text, inked fg (accent when focused), inset by the bevel + pad.
        const txt_col: Color = theme.ink(.{ .lit = c.focusLit(painter.ps.host_focused) });
        const txt_rgba = painter.resolveColor(txt_col, false);
        var buf: [10]u8 = undefined;
        const date_str = std.mem.print(&buf, "{d:0>4}-{d:0>2}-{d:0>2}", .{
            self.calendar.year, @backingInt(self.calendar.month), self.calendar.currentDay(),
        }) catch "????-??-??";
        painter.drawText(inner.x, inner.y, date_str, txt_rgba, bg_rgba);
    }

    fn onKeystroke(c: *Control, ks: Keystroke) bool {
        const self: *DatePicker = @fieldParentPtr("control", c);
        if (ks.isArrow()) return self.calendar.control.keystroke(ks);
        switch (ks) {
            .text => |cp| switch (cp) {
                '[', ',' => {
                    self.advanceMonth(.prev);
                    return true;
                },
                ']', '.' => {
                    self.advanceMonth(.next);
                    return true;
                },
                else => return false,
            },
            .chord => |ch| {
                if (self.allow_none and ch.mods.isNone() and (ch.key == .delete or ch.key == .backspace)) {
                    self.calendar.setDay(0);
                    self.control.invalidate(.visual);
                    return true;
                }
                return false;
            },
        }
    }
};

// ── tests ─────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

test "DatePicker: init sets year/month/day" {
    const dp = try DatePicker.init(2025, 6, 15);
    try testing.expectEqual(@as(u16, 2025), dp.getYear());
    try testing.expectEqual(Month.jun, dp.getMonth());
    try testing.expectEqual(@as(u8, 15), dp.getDay());
    try testing.expectEqual(core.Role.field, dp.control.role);
    try testing.expect(dp.control.on_keystroke != null);
    const wgt = dp.control.nativeWidget().?;
    try testing.expectEqual(core.WidgetKind.datepicker, wgt.kind());
    try testing.expectEqual(core.NativeWidget.Date{ .year = 2025, .month = 6, .day = 15 }, wgt.payload.datepicker);
}

test "DatePicker: measure returns CAL_MIN_W x DATE_PICKER_H when avail is large" {
    var dp = try DatePicker.init(2025, 6, 1);
    const d = dp.control.measure(.{ .w = 80, .h = 40 }, core.layout.cell);
    try testing.expectEqual(CAL_MIN_W, d.w);
    try testing.expectEqual(DATE_PICKER_H, d.h);
}

test "DatePicker: measure returns zero for zero avail" {
    var dp = try DatePicker.init(2025, 1, 1);
    const d = dp.control.measure(.{ .w = 0, .h = 0 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 0), d.w);
    try testing.expectEqual(@as(u16, 0), d.h);
}

test "DatePicker: advanceMonth increments month, rolls year" {
    var dp = try DatePicker.init(2025, 12, 15);
    dp.advanceMonth(.next); // December → January next year
    try testing.expectEqual(@as(u16, 2026), dp.getYear());
    try testing.expectEqual(Month.jan, dp.getMonth());
    try testing.expectEqual(@as(u8, 15), dp.getDay()); // day unchanged (Jan has 31 days)

    dp.advanceMonth(.prev); // back to December 2025
    try testing.expectEqual(@as(u16, 2025), dp.getYear());
    try testing.expectEqual(Month.dec, dp.getMonth());
}

test "DatePicker: advanceMonth clamps day to new month length" {
    var dp = try DatePicker.init(2025, 1, 31);
    dp.advanceMonth(.next); // January (31) → February (28 in 2025)
    try testing.expectEqual(Month.feb, dp.getMonth());
    try testing.expectEqual(@as(u8, 28), dp.getDay()); // clamped
}

test "DatePicker: Jan 31 -> Feb -> Mar stays 28, and a bound day signal is written back" {
    var dp = try DatePicker.init(2025, 1, 31);
    dp.advanceMonth(.next);
    dp.advanceMonth(.next);
    try testing.expectEqual(Month.mar, dp.getMonth());
    try testing.expectEqual(@as(u8, 28), dp.getDay()); // not 31 again

    var sig = Signal(u8).init(31);
    var dp2 = try DatePicker.init(2025, 1, 1);
    try dp2.calendar.bindDay(&sig);
    dp2.advanceMonth(.next);
    try testing.expectEqual(@as(u8, 28), sig.get()); // the app's signal sees a real date
}

test "DatePicker: bracket keys navigate months; arrow keys delegate to calendar" {
    var dp = try DatePicker.init(2025, 6, 10);
    try testing.expect(dp.control.keystroke(Keystroke.char(']'))); // next month
    try testing.expectEqual(Month.jul, dp.getMonth());
    try testing.expect(dp.control.keystroke(Keystroke.char('['))); // prev month
    try testing.expectEqual(Month.jun, dp.getMonth());
    // Arrow key (Right) delegated to calendar
    const old_day = dp.getDay();
    try testing.expect(dp.control.keystroke(Keystroke.key(.arrow_right))); // Right → next day
    try testing.expectEqual(old_day + 1, dp.getDay());
    // The month's last day: the Calendar keeps the arrow, so the DatePicker does too
    dp.calendar.setDay(30);
    try testing.expect(dp.control.keystroke(Keystroke.key(.arrow_right)));
    try testing.expectEqual(@as(u8, 30), dp.getDay());
    // Other keys not consumed
    try testing.expect(!dp.control.keystroke(Keystroke.char('z')));
}

test "DatePicker: header row renders YYYY-MM-DD" {
    var dp = try DatePicker.init(2025, 6, 15);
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
    var dp = try DatePicker.init(2025, 6, 1);
    _ = dp.control.measure(.{ .w = 24, .h = DATE_PICKER_H }, core.layout.cell);
    dp.control.arrange(.{ .x = 0, .y = 0, .w = 24, .h = DATE_PICKER_H });
    var s = try Surface.init(testing.allocator, 24, DATE_PICKER_H);
    defer s.deinit(testing.allocator);
    dp.control.render(&s);
    // Calendar header "Su" is at row 1 (header row is row 0)
    try testing.expectEqualStrings("S", s.at(0, 1).glyph());
    try testing.expectEqualStrings("u", s.at(1, 1).glyph());
}

test "DatePicker: children() returns the embedded calendar control, at the address it is walked at" {
    var dp = try DatePicker.init(2025, 6, 1);
    // Before any layout the walk already sees the calendar.
    try testing.expectEqual(@as(usize, 1), dp.control.vtable.children(&dp.control).len);
    try testing.expectEqual(&dp.calendar.control, dp.control.vtable.children(&dp.control)[0]);
    _ = dp.control.measure(.{ .w = 30, .h = 20 }, core.layout.cell);
    dp.control.arrange(.{ .x = 0, .y = 0, .w = 30, .h = 20 });

    // A measured AND arranged picker moved as a value: the clean-node early return skips the vtable, so only
    // a per-call derivation follows the copy.
    var moved = dp;
    _ = moved.control.measure(.{ .w = 30, .h = 20 }, core.layout.cell);
    moved.control.arrange(.{ .x = 0, .y = 0, .w = 30, .h = 20 });
    try testing.expectEqual(&moved.calendar.control, moved.control.vtable.children(&moved.control)[0]);
}

test "DatePicker: its OWN node carries the typed date, live, over the wire" {
    const semantic = @import("../semantic/semantic.zig");
    var dp = try DatePicker.init(2026, 9, 11);
    var wire = semantic.SemanticWire{};
    semantic.semanticView(&dp.control, .{ .host_focused = true, .overlay = null }, &wire);
    var buf: [256]u8 = undefined;
    const n = wire.serialize(&buf);
    var rd = semantic.SemWireReader.init(buf[0..n]);
    const first = rd.next().?; // the pre-order stream opens with the picker itself, before its Calendar
    try testing.expectEqual(core.Role.field, first.role);
    try testing.expectEqual(core.SemanticValue{ .date = .{ .year = 2026, .month = .sep, .day = 11 } }, first.typed);
    // Live: a month step moves the picker's own property with no render pass in between.
    dp.advanceMonth(.next);
    var wire2 = semantic.SemanticWire{};
    semantic.semanticView(&dp.control, .{ .host_focused = true, .overlay = null }, &wire2);
    try testing.expectEqual(core.SemanticValue{ .date = .{ .year = 2026, .month = .oct, .day = 11 } }, wire2.events[0].typed);
}

// ── native pixel paint — the sunken date field + drop affordance (rendering Projection 2) ───────────
const PixelSurface = pixel_surface.PixelSurface;
const Rgba = pixel_surface.Rgba;
const paletteIndex = pixel_surface.paletteIndex;

test "DatePicker native paint: a sunken field + the formatted date inked (the defining feature)" {
    var dp = try DatePicker.init(2025, 6, 15);
    dp.control.rect = .{ .x = 0, .y = 0, .w = 160, .h = 24 };
    var ps = try PixelSurface.init(testing.allocator, 160, 24);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 160, .h = 24 });
    dp.control.paint(&painter, dp.control.rect, &pxt.native_theme);
    // Sunken field: top-left band reads the calculated shadow (a darken of bevel_light).
    const lit = pxt.rgbaOf(.cyan, false); // bevel_light token
    const shadow = pixel_surface.shade(lit, pixel_surface.bevel_shadow_pct); // calculated shadow
    try testing.expectEqual(shadow, ps.get(0, 0));
    // The date text inks fg (green) somewhere on the field line.
    const fg = pxt.rgbaOf(.green, false);
    var found = false;
    var y: u32 = 0;
    while (y < 16 and !found) : (y += 1) {
        var x: u32 = 0;
        while (x < 100) : (x += 1) {
            if (ps.get(x, y) == fg) {
                found = true;
                break;
            }
        }
    }
    try testing.expect(found);
}

test "DatePicker native paint: a cell-only theme does NOT engage (no crash; surface stays zero)" {
    var dp = try DatePicker.init(2025, 6, 15);
    dp.control.rect = .{ .x = 0, .y = 0, .w = 160, .h = 24 };
    try testing.expect(!dp.control.paintEngages(&pxt.cell_only_theme));
    var ps = try PixelSurface.init(testing.allocator, 160, 24);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 160, .h = 24 });
    dp.control.paint(&painter, dp.control.rect, &pxt.cell_only_theme); // must not crash
    for (ps.pixels) |p| try testing.expectEqual(@as(Rgba, 0), p);
}

test "DatePicker native paint: the CELL render is UNCHANGED by the paint slot (dual-mode invariant)" {
    var dp = try DatePicker.init(2025, 6, 15);
    _ = dp.control.measure(.{ .w = 24, .h = DATE_PICKER_H }, core.layout.cell);
    dp.control.arrange(.{ .x = 0, .y = 0, .w = 24, .h = DATE_PICKER_H });
    var s = try Surface.init(testing.allocator, 24, DATE_PICKER_H);
    defer s.deinit(testing.allocator);
    dp.control.render(&s);
    try testing.expectEqualStrings("2", s.at(0, 0).glyph()); // "2025-..." header unchanged
    try testing.expectEqualStrings("-", s.at(4, 0).glyph());
}

test "DatePicker: init refuses an impossible date" {
    try testing.expectError(error.InvalidDate, DatePicker.init(2026, 0, 1));
    try testing.expectError(error.InvalidDate, DatePicker.init(2026, 13, 1));
    try testing.expectError(error.InvalidDate, DatePicker.init(0, 1, 1));
    try testing.expectError(error.InvalidDate, DatePicker.init(40000, 1, 1));
    try testing.expectError(error.InvalidDate, DatePicker.init(2026, 2, 29)); // not a leap year
    try testing.expectError(error.InvalidDate, DatePicker.init(2026, 4, 31));
    _ = try DatePicker.init(2026, 6, 0); // day 0 = no selection is supported
    _ = try DatePicker.init(2024, 2, 29);
}

test "DatePicker: advanceMonth across both year limits holds still, and a large step does not overflow" {
    var lo = try DatePicker.init(1, 1, 1);
    lo.advanceMonth(.prev);
    try testing.expectEqual(@as(u16, 1), lo.getYear());
    try testing.expectEqual(Month.jan, lo.getMonth());
    var hi = try DatePicker.init(9999, 12, 31);
    hi.advanceMonth(.next);
    try testing.expectEqual(@as(u16, 9999), hi.getYear());
    try testing.expectEqual(Month.dec, hi.getMonth());
    var dp = try DatePicker.init(2026, 1, 31);
    for (0..127) |_| dp.advanceMonth(.next); // 127 months on: 2036-08
    try testing.expectEqual(@as(u16, 2036), dp.getYear());
    try testing.expectEqual(Month.aug, dp.getMonth());
}

test "DatePicker native: the calendar starts below a native-control-high header (01M970B8H)" {
    var dp = try DatePicker.init(2025, 6, 15);
    const pm = core.PixelMetrics{};
    const ctx = pixel_surface.layoutContextNative(pixel_surface.font8x8_metrics, &pm);
    const d = dp.control.measure(.{ .w = 400, .h = 400 }, ctx);
    const hdr = ctx.nativeControlH(400);
    try testing.expectEqual(hdr + ctx.nativeLinesH(CAL_ROWS, 400), d.h);
    dp.control.arrange(.{ .x = 0, .y = 0, .w = d.w, .h = d.h });
    try testing.expectEqual(hdr, dp.calendar.control.rect.y); // not y + 1
    try testing.expectEqual(d.h - hdr, dp.calendar.control.rect.h);
    // The painted header field is that same height: its sunken frame's lit bottom row is the row above the grid.
    var ps = try PixelSurface.init(testing.allocator, d.w, d.h);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = d.w, .h = d.h });
    dp.control.paint(&painter, dp.control.rect, &pxt.native_theme);
    // (The field ends where ComboBox's drop button begins, so the bottom-right corner is the field's.)
    const field = PixelPainter.dropSplit(.{ .x = 0, .y = 0, .w = d.w, .h = hdr }, pm).field;
    try testing.expectEqual(pxt.rgbaOf(.cyan, false), ps.get(field.w - 1, hdr - 1));
    // Cells unchanged.
    dp.control.invalidate(.measure);
    const cd = dp.control.measure(.{ .w = 80, .h = 40 }, core.layout.cell);
    try testing.expectEqual(CAL_MIN_W, cd.w);
    try testing.expectEqual(DATE_PICKER_H, cd.h);
    dp.control.arrange(.{ .x = 0, .y = 0, .w = cd.w, .h = cd.h });
    try testing.expectEqual(@as(u16, 1), dp.calendar.control.rect.y);
}

test "DatePicker: prev from January rolls into the previous year's December; Jan 31 of a leap year goes to Feb 29" {
    var dp = try DatePicker.init(2024, 1, 31);
    dp.advanceMonth(.next);
    try testing.expectEqual(Month.feb, dp.getMonth());
    try testing.expectEqual(@as(u8, 29), dp.getDay()); // 2024 is a leap year
    dp.advanceMonth(.prev);
    dp.advanceMonth(.prev);
    try testing.expectEqual(@as(u16, 2023), dp.getYear());
    try testing.expectEqual(Month.dec, dp.getMonth());
    try testing.expectEqual(@as(u8, 29), dp.getDay()); // 29 still fits December
}

test "DatePicker: the header is painted from the stored height, not the painter's font (F12)" {
    var dp = try DatePicker.init(2026, 7, 1);
    const pm = core.PixelMetrics{};
    const ctx = pixel_surface.layoutContextNative(pixel_surface.font8x8_metrics, &pm);
    const d = dp.control.measure(.{ .w = 300, .h = 300 }, ctx);
    dp.control.arrange(.{ .x = 0, .y = 0, .w = d.w, .h = d.h });
    // A host whose painter font is taller than the font the picker was measured in: the layout (calendar
    // placement) used `_header_h`, so the field's sunken frame must end exactly there.
    dp._header_h = 40;
    var ps = try pixel_surface.PixelSurface.init(testing.allocator, d.w, d.h);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = d.w, .h = d.h });
    const theme = core.Theme{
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
    dp.control.paint(&painter, dp.control.rect, &theme);
    const lit = pixel_surface.default_palette[pixel_surface.paletteIndex(.cyan, false)];
    // The sunken frame's lit bottom edge sits on the last row of the stored header height.
    try testing.expectEqual(lit, ps.get(d.w / 2, 39));
}

test "DatePicker: a host that measured a native picker (PixelMetrics.date_picker_min) gets one field of that size, no calendar grid below it" {
    var pm = core.PixelMetrics{};
    pm.date_picker_min = .{ .w = 120, .h = 24 };
    const ctx = core.LayoutContext{ .textWidthFn = core.layout.cell.textWidthFn, .line_height = 8, .pixel = &pm };
    var dp = try DatePicker.init(2025, 6, 15);
    const d = dp.control.measure(.{ .w = 400, .h = 400 }, ctx);
    try testing.expectEqual(@as(u16, 120), d.w);
    try testing.expectEqual(@as(u16, 24), d.h);
    const small = dp.control.measure(.{ .w = 80, .h = 10 }, ctx);
    try testing.expectEqual(@as(u16, 80), small.w);
    try testing.expectEqual(@as(u16, 10), small.h);
}

test "DatePicker: allow_none lets Delete and Backspace clear the day (a bound signal and the semantic value follow); without it they do nothing" {
    var sig = Signal(u8).init(15);
    var dp = try DatePicker.init(2025, 6, 15);
    try dp.calendar.bindDay(&sig);
    try testing.expect(!dp.control.keystroke(Keystroke.key(.delete))); // off: not consumed, nothing changes
    try testing.expectEqual(@as(u8, 15), sig.get());
    dp.allow_none = true;
    try testing.expect(dp.control.nativeWidget().?.payload.datepicker.allow_none);
    try testing.expect(dp.control.keystroke(Keystroke.key(.delete)));
    try testing.expectEqual(@as(u8, 0), sig.get());
    try testing.expectEqual(core.SemanticValue.none, dp.control.vtable.semanticValue.?(&dp.control));
    sig.set(3);
    try testing.expect(dp.control.keystroke(Keystroke.key(.backspace)));
    try testing.expectEqual(@as(u8, 0), dp.getDay());
    try testing.expect(!dp.control.keystroke(Keystroke.with(.delete, .{ .ctrl = true }))); // a chord with a modifier is not the clear key
}
