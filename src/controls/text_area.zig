//! `TextArea` — the multi-line editor (and the chat-log view): one contiguous buffer, a selection that spans lines,
//! a viewport that follows the caret.
//!
//! **Buffer**: `TextAreaTyped(cap)` holds `cap` bytes of UTF-8 inline, `\n` between lines, no heap. `TextArea` is
//! `TextAreaTyped(4096)`. Capacity is bytes, not lines: a keystroke or paste that does not fit is refused whole (nothing
//! changes, no callback); `setText` returns `error.TooLong`; `appendLine` drops the oldest lines until the new one
//! fits. The text is `slice()`, always LF on every face (the win32 backend converts to and from the EDIT's CRLF).
//! `ed` (`text/edit.zig`) holds the length, caret and selection anchor as byte offsets into that one buffer; every
//! content change goes through `edit.replace`, which reports whether the text changed before it writes.
//!
//! **Keys**: text inserts, Enter inserts `\n`, Backspace and Delete delete a scalar (or the selection); Left/Right,
//! Up/Down (the column is kept across a short line), Home/End (row bounds; with Ctrl the document's), PageUp/PageDown
//! (a viewport less a row) move the caret; Shift extends the selection. Ctrl+A selects all; Ctrl+C, Ctrl+X, Ctrl+V go
//! through `core.clipboard`. Left at the start, Right at the end, Up on the first row and Down on the last are declined
//! (nothing to collapse), so a FocusRing keeps them in the field; Tab and Escape are declined. `read_only` refuses
//! every key that would change the text; movement, selection and copy work.
//!
//! **Viewport**: `view_off` is the byte offset of the first visible row and `view` says who decides it: `.caret`
//! (the caret stays visible), `.free` (the reader scrolled: `scrollLines`, `pageUp`/`pageDown`, the wheel) or `.tail`
//! (pinned to the last rows, set when a `follow_tail` reader scrolls to the end). `resolveTop` is the one function the
//! cell render, the pixel paint and `text_caret` share, so the faces cannot disagree. An edit keeps the anchor on the
//! same line (`shiftView`), so a paged-up log reader does not move under arrivals and clamps to the oldest line when
//! theirs is evicted. A row is a screen line: a line wider than the field soft-wraps (`text/wrap.zig`, at the inner width less the caret
//! glyph), on every face, so there is no horizontal scroll and the caret never leaves the visible area. Up/Down/Home/End
//! work by row; a caret at a soft break is drawn at the start of the next row, except after End on a row that ends in a hard mid-word break (no whitespace), which keeps it at that row's end (`end_affinity`).
//!
//! **IME composition**: `VTable.text_preedit` hands the editor the composition in progress (a `read_only` one takes none). It
//! is wrapped with its line at the caret and drawn underlined on every row it spans, never in the buffer. While it is
//! active the rows are keyed by display offset (`key`/`unkey`), so a composition that wraps gives each of its rows its
//! own key. A key, `setText` or a native read-back ends it. The last row of a line draws no trailing spaces past the
//! wrap width, so the caret after them stays inside the field.
//!
//! **Log stance**: `appendLine` adds a line at the end; the caret follows only when it sat at the end with no
//! selection, and the view mode is untouched. `follow_tail` also makes the native EDIT scroll to the end after each
//! push; `read_only` makes it read-only.
//!
//! **Reactivity**: `on_change` receives the text on every change; `out_sig` (bind with `bindOutput`) is written with
//! `Signal.replace` first, so a handler that reads the signal never sees the old length over new bytes. Both carry
//! the live buffer, valid until the next mutation.
//!
//! **Semantic face**: `role = .field`, focusable, `WidgetKind.textarea`; its text is its value. The native EDIT's typing
//! comes back through `Control.native_edit`.

const std = @import("std");
const core = @import("../core/core.zig");
const Keystroke = core.Keystroke;
const Key = @import("../input/key.zig").Key;
const render = @import("../render/render.zig");
const pixel_surface = render.pixel_surface;
const pxt = pixel_surface.testing;
const PixelPainter = pixel_surface.PixelPainter;
const Signal = @import("../reactivity/reactivity.zig").Signal;
const unicode = @import("../text/unicode.zig");
const text_mod = @import("../text/text.zig");
const wrap = text_mod.wrap;
const edit = text_mod.edit;
const text_row = @import("text_row.zig");
const pointer = @import("../input/pointer.zig");
const Control = core.Control;
const Size = core.Size;
const Rect = core.Rect;
const Surface = core.Surface;
const Color = core.Color;
const Theme = core.Theme;

/// A multi-line editable text field with `cap` bytes of inline storage.
pub fn TextAreaTyped(comptime cap: usize) type {
    return struct {
        const Self = @This();

        /// Who decides the first visible row.
        const View = enum { caret, free, tail };

        control: Control,
        /// Inline byte buffer; the text is `buf[0..ed.len]`, UTF-8, lines separated by `\n`.
        buf: [cap]u8 = undefined,
        /// Length, caret and selection anchor over `buf` (`text/edit.zig`).
        ed: edit.State = .{},
        /// LOG stance (the chat-log contract; both default off, the editor behavior): `follow_tail` tells the native
        /// backend to scroll-to-end after each text push and lets a reader who scrolls to the end pin the view there;
        /// `read_only` realizes the native EDIT read-only and refuses every text-changing key on the software faces.
        follow_tail: bool = false,
        read_only: bool = false,
        /// Byte offset of the first visible row; a row start. Written back by the render and paint passes with
        /// the resolved top (the scratch-write precedent of `widgetFn`).
        view_off: usize = 0,
        view: View = .caret,
        /// The column Up/Down/PageUp/PageDown aim for, in the unit last measured in; set by the first of a run.
        goal_x: ?u16 = null,
        /// Row affinity at a hard soft break (a row that ends where the next begins, no whitespace between): when it
        /// equals the caret, the caret sits at the END of the row before that offset, not the start of the next. Set
        /// by End; any other caret move or edit clears it.
        end_affinity: ?usize = null,
        /// `wrapW` when `end_affinity` was set: a different width re-breaks the rows and voids it.
        affinity_w: u16 = 0,
        /// Viewport height in rows as last seen by a software pass: what a page means. 0 until the first pass.
        last_view_rows: usize = 0,
        /// The wheel's remainder, in 120ths of a line.
        wheel_acc: pointer.WheelAccum = .{},
        /// The IME composition in progress (`VTable.text_preedit`): drawn at the caret, never in the buffer. A
        /// `read_only` field never stores one.
        preedit: edit.Preedit = .{},
        /// Optional callback fired on every change, with the live text.
        on_change: ?*const fn (*Control, text: []const u8, ctx: ?*anyopaque) void = null,
        /// Optional outbound signal: a change publishes `slice()` to it with `Signal.replace`, before `on_change`.
        out_sig: ?*Signal([]const u8) = null,

        const vtable = Control.VTable{
            .measure = measureFn,
            .arrange = core.noopArrange,
            .render = renderFn,
            .children = core.noopChildren,
            .paint = paintFn,
            .text_caret = caretFn,
            .text_preedit = preeditFn,
            .text_multiline = multilineFn,
            .native = .{ .widget = widgetFn }, // WidgetKind.textarea (see the file-header doc comment)
            .semanticCaret = semanticCaretFn,
            .semanticSelect = semanticSelectFn,
            .semanticRows = semanticRowsFn,
            .semanticScroll = semanticScrollFn,
        };

        /// `VTable.semanticRows`: the start of every screen row at the wrap width last laid out in, from `rowsOfLine` (the rows drawn),
        /// one logical line after another. While a composition is active the rows are the display rows and each start is read as the
        /// buffer offset it draws from, a row the composition alone fills folding into the one before it.
        fn semanticRowsFn(c: *const Control, alloc: std.mem.Allocator) std.mem.Allocator.Error![]const u32 {
            const self: *const Self = @fieldParentPtr("control", c);
            const t = self.slice();
            const Collect = struct {
                self: *const Self,
                list: *std.ArrayList(u32),
                alloc: std.mem.Allocator,
                t: []const u8,
                failed: bool = false,
                pub fn row(f: *@This(), r: Row) bool {
                    const at: u32 = @intCast(f.self.unkey(r.start));
                    if (at > 0 and at < f.t.len and f.t[at - 1] == '\r' and f.t[at] == '\n') return true; // a CRLF is one break: no row starts inside it
                    if (f.list.items.len > 0 and at <= f.list.items[f.list.items.len - 1]) return true;
                    f.list.append(f.alloc, at) catch {
                        f.failed = true;
                        return false;
                    };
                    return true;
                }
            };
            var list: std.ArrayList(u32) = .empty;
            errdefer list.deinit(alloc);
            var col = Collect{ .self = self, .list = &list, .alloc = alloc, .t = t };
            const w = self.wrapW();
            const m = self.measurer();
            var ls: usize = 0;
            while (true) {
                const before = list.items.len;
                self.rowsOfLine(ls, w, m, &col);
                if (col.failed) return error.OutOfMemory;
                if (list.items.len == before and (before == 0 or ls > list.items[before - 1])) try list.append(alloc, @intCast(ls)); // an empty line is a row
                const le = edit.lineEnd(t, ls);
                if (le >= t.len) break;
                ls = le + 1;
            }
            return list.toOwnedSlice(alloc);
        }

        /// `VTable.semanticScroll`: the row holding `offset` at the top of the viewport (or the bottom), as far as the text allows, as a reader
        /// scrolling would leave it. Nothing before the first render, when the viewport's height is not known.
        fn semanticScrollFn(c: *Control, offset: usize, align_top: bool) void {
            const self: *Self = @fieldParentPtr("control", c);
            const rows = self.last_view_rows;
            if (rows == 0) return;
            const t = self.slice();
            const row = self.rowStart(self.key(unicode.floorScalar(t, @min(offset, t.len))));
            const tail_top = self.rowsBack(self.rowStart(self.key(self.ed.len)), rows - 1);
            var target = if (align_top) row else self.rowsBack(row, rows - 1);
            if (target > tail_top) target = tail_top;
            self.view_off = self.unkey(target);
            self.view = if (self.follow_tail and target == tail_top) .tail else .free;
            self.control.invalidate(.visual);
        }

        /// `VTable.semanticCaret`: the caret, the selection anchor and the first visible row, as bytes of `slice()`.
        fn semanticCaretFn(c: *const Control) core.SemanticCaret {
            const self: *const Self = @fieldParentPtr("control", c);
            return .{ .caret = self.ed.caret, .anchor = self.ed.anchor orelse self.ed.caret, .view = self.unkey(self.resolveTop(self.viewRows())), .view_rows = if (self.last_view_rows == 0) null else self.last_view_rows };
        }

        /// `VTable.semanticSelect`: the selection `[lo, hi)` with the caret at `hi` (UI Automation's `Select`); both ends snap down to a scalar.
        fn semanticSelectFn(c: *Control, lo: usize, hi: usize) void {
            const self: *Self = @fieldParentPtr("control", c);
            self.dropPreedit();
            const t = self.slice();
            const a = unicode.floorScalar(t, @min(lo, t.len));
            const b = unicode.floorScalar(t, @min(hi, t.len));
            self.moveCaret(a, false);
            if (a != b) self.moveCaret(b, true);
        }

        fn multilineFn(_: *const Control) bool {
            return true;
        }

        /// The caret's rect in the unit last measured in: its row's width before the caret, at the row's offset in
        /// the window both faces draw (`resolveTop`).
        fn caretFn(c: *const Control) Rect {
            const self: *const Self = @fieldParentPtr("control", c);
            const ctx = c.last_ctx orelse return .{};
            const pad: u16 = if (ctx.pixel) |m| m.fieldInset() else 0;
            const lh: u16 = @max(1, ctx.line_height);
            const rows: usize = @max(1, (c.rect.h -| pad -| pad) / lh);
            const top = self.resolveTop(rows);
            const crow = self.caretRow();
            const cr = crow.start;
            var idx: usize = 0;
            var row = top;
            while (row < cr) {
                row = self.rowNext(row) orelse break;
                idx += 1;
            }
            const vis: u16 = @intCast(@min(idx, std.math.maxInt(u16)));
            const x: u16 = if (self.preedit.active())
                text_row.caretAdvance(ctx, self.slice()[crow.bs..crow.be], crow.bs, self.rowDeco(crow, null))
            else
                ctx.textWidth(self.slice()[crow.bs..@min(self.ed.caret, self.shownEnd(crow))]);
            return .{
                .x = c.rect.x +| pad +| x,
                .y = c.rect.y +| pad +| vis *| lh,
                .w = ctx.textWidth("|"),
                .h = ctx.line_height,
            };
        }

        /// The native-widget projection: `.textarea`, carrying the text itself (LF; the win32 backend converts).
        fn widgetFn(c: *const Control) core.NativeWidget {
            const self: *const Self = @fieldParentPtr("control", c);
            return .{
                .text = self.slice(),
                .payload = .{
                    .textarea = .{
                        .follow_tail = self.follow_tail,
                        .read_only = self.read_only,
                        // The EDIT counts UTF-16 units (a newline is two), the buffer UTF-8 bytes: state what is left.
                        .text_room = cap - self.ed.len,
                    },
                },
            };
        }

        // ── the IME composition ─────────────────────────────────────────────────────────────────────

        /// `VTable.text_preedit`: a non-empty composition over a selection first deletes the selection (one change).
        /// The rows re-measure: the composition shifts the rows after it.
        fn preeditFn(c: *Control, txt: []const u8, cursor: ?core.PreeditCursor) void {
            const self: *Self = @fieldParentPtr("control", c);
            if (self.read_only) return;
            if (txt.len > 0) if (edit.selection(self.ed)) |r| {
                _ = self.apply(r.lo, r.hi, "");
            };
            self.preedit.set(txt, cursor);
            self.control.invalidate(.measure);
        }

        /// End an active composition (a key, `setText` or a native read-back replaces what it was anchored to).
        fn dropPreedit(self: *Self) void {
            if (!self.preedit.active()) return;
            self.preedit.clear();
            self.control.invalidate(.measure);
        }

        // ── accessors ───────────────────────────────────────────────────────────────────────────────

        /// The text, `\n`-separated: a slice into the inline buffer, valid until the next mutation.
        pub fn slice(self: anytype) []const u8 {
            return edit.text(&self.buf, self.ed);
        }

        /// The normalized [lo, hi) byte range of the selection, or null (a zero-width selection is none).
        pub fn selRange(self: *const Self) ?edit.Range {
            return edit.selection(self.ed);
        }

        /// Number of `\n`-separated lines (1 for an empty text).
        pub fn lineCount(self: *const Self) usize {
            return 1 + std.mem.count(u8, self.slice(), "\n");
        }

        /// The `i`-th line (without its `\n`), null past the end.
        pub fn lineAt(self: *const Self, i: usize) ?[]const u8 {
            var it = std.mem.splitScalar(u8, self.slice(), '\n');
            var n: usize = 0;
            while (it.next()) |line| : (n += 1) {
                if (n == i) return line;
            }
            return null;
        }

        /// The last line (what the log's newest entry is).
        pub fn lastLine(self: *const Self) []const u8 {
            const t = self.slice();
            return t[edit.lineStart(t, t.len)..];
        }

        /// Wire an outbound signal: later changes publish the text to it.
        pub fn bindOutput(self: *Self, sig: *Signal([]const u8)) void {
            self.out_sig = sig;
        }

        // ── content changes: every one goes through `change` ────────────────────────────────────────

        /// Replace `[lo, hi)` with `bytes` through the edit core. On a change the view anchor follows (`shiftView`)
        /// and the remembered column is dropped. Does not notify.
        fn change(self: *Self, lo: usize, hi: usize, bytes: []const u8) edit.Outcome {
            const o = edit.replace(&self.buf, &self.ed, lo, hi, bytes);
            if (o == .changed) {
                self.shiftView(lo, hi, bytes.len);
                self.goal_x = null;
                self.end_affinity = null;
            }
            return o;
        }

        /// `change`, then the notification.
        fn apply(self: *Self, lo: usize, hi: usize, bytes: []const u8) edit.Outcome {
            const o = self.change(lo, hi, bytes);
            self.notify(o);
            return o;
        }

        /// Keep `view_off` on the line it named after `[lo, hi)` became `n` bytes: unchanged when at or before `lo`,
        /// shifted when at or past `hi`, else (inside the replaced span) `lo`; then snapped to its row start.
        fn shiftView(self: *Self, lo: usize, hi: usize, n: usize) void {
            var v = self.view_off;
            if (v <= lo) {} else if (v >= hi) {
                v = v - (hi - lo) + n;
            } else v = lo;
            self.view_off = self.rowStart(@min(v, self.ed.len));
        }

        /// What a change did. `.rejected`: nothing happened. Otherwise the signal is written (when the text changed,
        /// or the signal no longer reads this buffer: an outside writer moved it) and then `on_change` runs.
        fn notify(self: *Self, o: edit.Outcome) void {
            if (o == .rejected) return;
            self.control.invalidate(.measure);
            const txt = self.slice();
            if (self.out_sig) |sig| {
                const cur = sig.get();
                if (o == .changed or cur.ptr != txt.ptr or cur.len != txt.len) sig.replace(txt);
            }
            if (self.on_change) |h| h(&self.control, txt, self.control.ctx);
        }

        /// Replace the whole text, as one change that notifies once; the caret goes to the end and the view to the
        /// caret. `error.TooLong` (and nothing changes) when `txt` is longer than `cap`.
        pub fn setText(self: *Self, txt: []const u8) error{TooLong}!void {
            if (txt.len > cap) return error.TooLong;
            self.dropPreedit();
            const o = self.change(0, self.ed.len, txt);
            self.view = .caret;
            self.view_off = 0;
            self.notify(o);
        }

        /// Append one line at the END (the LOG api): drops the oldest lines until it fits (a line longer than `cap` is
        /// cut at a scalar boundary), then adds `\n` (unless the text is empty) and the line. A caret that sat at the
        /// end with no selection follows; any other caret or selection stays on its text. The view mode is
        /// untouched. Notifies once per call, when the text changed.
        pub fn appendLine(self: *Self, txt: []const u8) void {
            const line = unicode.cutScalar(txt, cap);
            // A line that points into our own buffer (`appendLine(lastLine())`, the C `get_text` pointer) would be
            // moved or overwritten by the eviction below. Evictions only slide the text down by `k` bytes: a line
            // starting at or after `k` survives at `p - k`; only the part inside the first `k` bytes needs staging.
            const base = @intFromPtr(&self.buf);
            const at = @intFromPtr(line.ptr);
            if (line.len == 0 or at < base or at >= base + cap) return self.appendBytes(line, null);
            const p = at - base;
            const k = self.evictBytes(line.len);
            if (p >= k) return self.appendBytes("", .{ .off = p - k, .n = line.len });
            self.appendRotated(p, k, line.len);
        }

        /// How many bytes of the oldest lines `appendLine` of an `n`-byte line drops.
        fn evictBytes(self: *const Self, n: usize) usize {
            const t = self.slice();
            var k: usize = 0;
            while (t.len - k > 0 and t.len - k + 1 + n > cap) {
                const e = edit.lineEnd(t, k);
                k = if (e < t.len) e + 1 else t.len;
            }
            return k;
        }

        /// `appendLine` for the `n`-byte line at `buf[p..]` that starts inside the `k` bytes about to be evicted
        /// (`p < k`): it needs no staging buffer, so the stack cost is constant however large `cap` is. The line is
        /// `head ++ rest`: `head` is its part inside the evicted bytes, `rest` its part that survives (a prefix of
        /// the surviving text). With `T = P ++ head ++ M ++ S` (the text before `p`, the line's head, the evicted
        /// bytes after it, the survivors) the result is `S ++ "\n" ++ head ++ rest`: `M` is dropped, `head ++ S`
        /// is rotated to `S ++ head` in place (three reversals), `P` is dropped, and the rest is `S`'s prefix.
        fn appendRotated(self: *Self, p: usize, k: usize, n: usize) void {
            const was_end = self.ed.caret == self.ed.len and self.ed.anchor == null;
            var saved = self.ed;
            saved.caret -|= k;
            if (saved.anchor) |a| saved.anchor = a -| k;
            const head = @min(n, k - p);
            const v0 = self.view_off;
            var changed = false;
            if (k > p + head) {
                if (self.change(p + head, k, "") == .changed) changed = true;
            }
            const end = self.ed.len;
            const mid = p + head;
            std.mem.reverse(u8, self.buf[p..mid]);
            std.mem.reverse(u8, self.buf[mid..end]);
            std.mem.reverse(u8, self.buf[p..end]); // `S ++ head` now sits at `p`
            if (p > 0 and self.change(0, p, "") == .changed) changed = true;
            const surv = end - mid;
            if (surv > 0) {
                if (self.change(surv, surv, "\n") == .changed) changed = true;
            }
            if (n > head) {
                if (self.change(self.ed.len, self.ed.len, self.buf[0 .. n - head]) == .changed) changed = true;
            }
            // The reversals above write `buf` behind `shiftView`'s back: put the view where `appendBytes`'s
            // `change(0, k, "")` would (on the same logical line; a view inside the evicted head goes to 0).
            self.view_off = self.rowStart(@min(if (v0 >= k) v0 - k else 0, self.ed.len));
            self.restoreCaret(was_end, saved);
            if (changed) self.notify(.changed);
        }

        /// After an append: the caret follows the end when it sat there, else it stays on its text (`saved`).
        fn restoreCaret(self: *Self, was_end: bool, saved: edit.State) void {
            if (was_end) {
                self.ed.caret = self.ed.len;
                self.ed.anchor = null;
            } else {
                self.ed.caret = @min(saved.caret, self.ed.len);
                self.ed.anchor = if (saved.anchor) |a| @min(a, self.ed.len) else null;
            }
        }

        /// Append `head` and then the `rest` bytes of `buf` (a line that survived the eviction, read after it).
        fn appendBytes(self: *Self, head: []const u8, rest: ?struct { off: usize, n: usize }) void {
            const total = head.len + if (rest) |r| r.n else 0;
            const was_end = self.ed.caret == self.ed.len and self.ed.anchor == null;
            var saved = self.ed;
            var changed = false;
            while (self.ed.len > 0 and self.ed.len + 1 + total > cap) {
                const t = self.slice();
                const e = edit.lineEnd(t, 0);
                const k = if (e < t.len) e + 1 else t.len;
                if (self.change(0, k, "") == .changed) changed = true;
                saved.caret -|= k;
                if (saved.anchor) |a| saved.anchor = a -| k;
            }
            if (self.ed.len > 0) {
                if (self.change(self.ed.len, self.ed.len, "\n") == .changed) changed = true;
            }
            if (self.change(self.ed.len, self.ed.len, head) == .changed) changed = true;
            if (rest) |r| {
                if (self.change(self.ed.len, self.ed.len, self.buf[r.off..][0..r.n]) == .changed) changed = true;
            }
            self.restoreCaret(was_end, saved);
            if (changed) self.notify(.changed);
        }

        // ── rows: the only code that finds where a screen line starts and ends ─────────────────────

        /// One screen line: buffer offsets of its first byte, the exclusive end of what it draws (trailing
        /// whitespace at a soft break is trimmed; the last row of a logical line is not), and the start of the following row (null at the document's end).
        ///
        /// While a preedit is active the rows are the DISPLAY rows: `start`, `end` and `next` are display keys (below),
        /// `bs`/`be` the buffer bytes the row draws (equal to `start`/`end` otherwise), and `pre` the piece of the
        /// composition the row shows: the slice `[from, to)` of it, drawn `at` bytes into the row's buffer bytes.
        const Row = struct {
            start: usize,
            end: usize,
            next: ?usize,
            bs: usize,
            be: usize,
            pre: ?Pre = null,
        };
        const Pre = struct { at: usize, from: usize, to: usize };

        /// Row keys. With no composition a key is a buffer offset. With one, the composition sits at the caret `k`
        /// and a key is the DISPLAY offset: `b` up to `k`, `b + len` after it (so every row, including each one the
        /// composition spans, has its own key). `key`/`unkey` convert; inside the composition `unkey` is `k`.
        fn key(self: *const Self, b: usize) usize {
            if (!self.preedit.active() or b <= self.ed.caret) return b;
            return b + self.preedit.len;
        }

        fn unkey(self: *const Self, k: usize) usize {
            if (!self.preedit.active() or k <= self.ed.caret) return k;
            const end = self.ed.caret + self.preedit.len;
            return if (k < end) self.ed.caret else k - self.preedit.len;
        }

        /// The wrap width in the unit last measured in: the inner width less the caret glyph, at least 1. 0 means
        /// "not laid out" (no layout context yet, or an empty rect): nothing wraps.
        fn wrapW(self: *const Self) u16 {
            const ctx = self.control.last_ctx orelse return 0;
            const rect_w = self.control.rect.w;
            if (rect_w == 0) return 0;
            const pad: u16 = if (ctx.pixel) |m| m.fieldInset() else 0;
            const inner = rect_w -| 2 *| pad;
            return @max(1, inner -| ctx.textWidth("|"));
        }

        /// Run `sink.row(Row) bool` over the rows of the logical line starting at `line_start`, in order, until it
        /// returns false. `w` is the wrap width (0: no wrapping), `m` the measurer.
        fn rowsOfLine(self: *const Self, line_start: usize, w: u16, m: anytype, sink: anytype) void {
            const t = self.slice();
            const le = edit.lineEnd(t, line_start);
            const k = self.ed.caret;
            const pre = self.preedit.slice();
            // The composition is in this line when the caret is.
            const here = pre.len > 0 and line_start <= k and k <= le;
            const kr = if (here) k - line_start else 0; // the caret within the line
            const base_key = self.key(line_start);
            const pre_len_here: usize = if (here) pre.len else 0;
            const after: ?usize = if (le < t.len) self.key(le + 1) else null;
            const Adapter = struct {
                self: *const Self,
                ls: usize,
                kr: usize,
                plen: usize,
                here: bool,
                base: usize,
                out: @TypeOf(sink),
                pending: ?wrap.Line = null,
                stopped: bool = false,
                /// A display offset in the line as a buffer offset.
                fn buf(a: *const @This(), d: usize) usize {
                    if (!a.here or d <= a.kr) return a.ls + d;
                    if (d < a.kr + a.plen) return a.ls + a.kr;
                    return a.ls + d - a.plen;
                }
                /// The row for `p` ending (display) at `de` and (buffer) at `be`.
                fn mk(a: *const @This(), p: wrap.Line, de: usize, be: usize, next: ?usize) Row {
                    const bs = a.buf(p.start);
                    var r = Row{ .start = a.base + p.start, .end = a.base + de, .next = next, .bs = bs, .be = be };
                    if (a.here) {
                        const lo = @max(p.start, a.kr);
                        const hi = @min(de, a.kr + a.plen);
                        if (lo < hi) r.pre = .{ .at = a.self.ed.caret - bs, .from = lo - a.kr, .to = hi - a.kr };
                    }
                    return r;
                }
                pub fn line(a: *@This(), l: wrap.Line) bool {
                    if (a.pending) |p| {
                        if (!a.out.row(a.mk(p, p.end, a.buf(p.end), a.base + l.start))) {
                            a.stopped = true;
                            return false;
                        }
                    }
                    a.pending = l;
                    return true;
                }
            };
            var ad = Adapter{ .self = self, .ls = line_start, .kr = kr, .plen = pre.len, .here = here, .base = base_key, .out = sink };
            if (here) {
                wrap.forEachLine(&[_][]const u8{ t[line_start..k], pre, t[k..le] }, w, m, &ad);
            } else {
                wrap.forEachLine(&[_][]const u8{t[line_start..le]}, w, m, &ad);
            }
            if (!ad.stopped) {
                // The last row runs to the real line end: `wrap` trims whitespace at the end of its text, but only a soft
                // break trims; trailing spaces on a logical line are text the caret can sit after.
                if (ad.pending) |p| _ = sink.row(ad.mk(p, le - line_start + pre_len_here, le, after));
            }
        }

        /// The row `off` is in: the last row of its logical line whose start is `<= off`.
        fn rowAt(self: *const Self, off: usize) Row {
            const Find = struct {
                off: usize,
                best: ?Row = null,
                pub fn row(f: *@This(), r: Row) bool {
                    if (r.start > f.off) return false;
                    f.best = r;
                    return true;
                }
            };
            const t = self.slice();
            const ls = edit.lineStart(t, @min(self.unkey(off), t.len));
            var f = Find{ .off = off };
            self.rowsOfLine(ls, self.wrapW(), self.measurer(), &f);
            return f.best orelse .{ .start = self.key(ls), .end = self.key(ls), .next = null, .bs = ls, .be = ls };
        }

        /// The row the caret is drawn on and the row keys act from: the row its offset starts, or, when `end_affinity`
        /// holds, the row that ends there.
        fn caretRow(self: *const Self) Row {
            // A composition: the row its cursor is on (the last row starting at or before the cursor's display offset).
            if (self.preedit.active()) return self.rowAt(self.ed.caret + self.preedit.cur.start);
            if (self.affinity() == self.ed.caret and self.ed.caret > 0) return self.rowAt(self.ed.caret - 1);
            return self.rowAt(self.ed.caret);
        }

        /// `end_affinity` while the width it was set under still holds.
        fn affinity(self: *const Self) ?usize {
            if (self.end_affinity != null and self.affinity_w == self.wrapW()) return self.end_affinity;
            return null;
        }

        /// The caret as drawn on `row`, honouring `end_affinity` (null: not on this row).
        fn caretOn(self: *const Self, row: Row) ?usize {
            const c = self.ed.caret;
            if (self.preedit.active()) return null; // the composition carries the caret (`rowDeco`)
            if (self.affinity() == c) {
                if (row.next == c) return c;
                if (row.start == c) return null;
            }
            return rowCaret(row, c);
        }

        /// The start of the row `off` is in.
        fn rowStart(self: *const Self, off: usize) usize {
            return self.rowAt(off).start;
        }

        /// The exclusive end of what the row starting at `row_start` draws.
        fn rowEnd(self: *const Self, row_start: usize) usize {
            return self.rowAt(row_start).end;
        }

        /// The start of the row after the one at `row_start`; null when it is the last.
        fn rowNext(self: *const Self, row_start: usize) ?usize {
            return self.rowAt(row_start).next;
        }

        /// The caret `c` as drawn on `row`: owned by the last row whose start is `<= c`, clamped to what the row draws.
        fn rowCaret(row: Row, c: usize) ?usize {
            if (c < row.start) return null;
            if (row.next) |n| if (c >= n) return null;
            return @min(c, row.end);
        }

        /// Where the text of `row` stops being shown: its end, less trailing whitespace the field has no room for.
        /// The last row of a line keeps its trailing spaces (the caret can sit after them) but the wrap width is
        /// all there is to draw in, so a caret after them is drawn at the last column that fits, not past the field.
        fn shownEnd(self: *const Self, row: Row) usize {
            const w = self.wrapW();
            if (w == 0) return row.be;
            const t = self.slice();
            const m = self.measurer();
            var e = row.be;
            while (e > row.bs and t[e - 1] == ' ' and m.textWidth(t[row.bs..e]) > w) e -= 1;
            return e;
        }

        /// The decoration `row` is drawn with: the composition's piece on a row that shows it (its cursor translated
        /// into the piece), else the caret/selection as usual. While a composition is active no other row has a caret.
        fn rowDeco(self: *const Self, row: Row, sel: ?edit.Range) text_row.Deco {
            if (self.preedit.active()) {
                const p = row.pre orelse return .{};
                const cur = self.preedit.cur;
                const all = self.preedit.slice();
                var d = text_row.Deco{ .caret = row.bs + p.at, .preedit = all[p.from..p.to] };
                if (cur.start == cur.end) {
                    // A caret belongs to the row it is in; at a row boundary, to the next row (the last keeps its end).
                    if (cur.start >= p.from and (cur.start < p.to or (cur.start == p.to and p.to == all.len)))
                        d.pre_cur = .{ .start = @intCast(cur.start - p.from), .end = @intCast(cur.start - p.from) };
                } else {
                    const lo = @max(cur.start, p.from);
                    const hi = @min(cur.end, p.to);
                    if (lo < hi) d.pre_cur = .{ .start = @intCast(lo - p.from), .end = @intCast(hi - p.from) };
                }
                return d;
            }
            const caret = if (sel == null) self.caretOn(row) else null;
            return .{ .caret = if (caret) |c| @min(c, self.shownEnd(row)) else null, .sel = sel };
        }

        /// The start of the row `n` rows above the one `off` is in (the first row at most): within the logical line
        /// while a row precedes, else the last row of the line above (the row containing the `\n` before it).
        fn rowsBack(self: *const Self, off: usize, n: usize) usize {
            var at = self.rowStart(off);
            var i: usize = 0;
            while (i < n and at > 0) : (i += 1) at = self.rowStart(at - 1);
            return at;
        }

        /// The start of the row `n` rows below the one at `off`; null when the text runs out first.
        fn rowsFwd(self: *const Self, off: usize, n: usize) ?usize {
            var at = self.rowStart(off);
            var i: usize = 0;
            while (i < n) : (i += 1) at = self.rowNext(at) orelse return null;
            return at;
        }

        // ── viewport ────────────────────────────────────────────────────────────────────────────────

        /// The first visible row for a viewport `rows` tall: the one rule all three consumers share. The anchor is
        /// clamped to the last full screen; `.tail` is that screen, `.free` the anchor, `.caret` the anchor moved
        /// just far enough to show the caret's row.
        fn resolveTop(self: *const Self, rows_in: usize) usize {
            const rows = @max(rows_in, 1);
            const len = self.key(self.ed.len);
            const tail = self.rowsBack(self.rowStart(len), rows - 1);
            const v = @min(self.rowStart(@min(self.key(self.view_off), len)), tail);
            return switch (self.view) {
                .tail => tail,
                .free => v,
                .caret => blk: {
                    const cr = self.caretRow().start;
                    if (cr < v) break :blk cr;
                    if (self.rowsFwd(v, rows)) |r| {
                        if (cr >= r) break :blk self.rowsBack(cr, rows - 1);
                    }
                    break :blk v;
                },
            };
        }

        fn viewRows(self: *const Self) usize {
            return if (self.last_view_rows == 0) 1 else self.last_view_rows;
        }

        /// Scroll the viewport by `delta` rows (positive toward the end), as a reader: the view becomes `.free`,
        /// or `.tail` when a `follow_tail` log reaches the last screen. True when the first visible row moved;
        /// false at either end or before the first render (the viewport height is not yet known).
        pub fn scrollLines(self: *Self, delta: i32) bool {
            const rows = self.last_view_rows;
            if (rows == 0) return false;
            const top = self.resolveTop(rows);
            const tail_top = self.rowsBack(self.rowStart(self.key(self.ed.len)), rows - 1);
            var target = if (delta < 0)
                self.rowsBack(top, @as(usize, @intCast(-@as(i64, delta))))
            else
                self.rowsFwd(top, @intCast(delta)) orelse tail_top;
            if (target > tail_top) target = tail_top;
            if (target == top) return false;
            self.view_off = self.unkey(target);
            self.view = if (self.follow_tail and target == tail_top) .tail else .free;
            self.control.invalidate(.visual);
            return true;
        }

        /// Page the viewport up one screen (the host routes PgUp here for a log outside the focus ring).
        pub fn pageUp(self: *Self) void {
            _ = self.scrollLines(-@as(i32, @intCast(@max(self.last_view_rows, 1))));
        }

        /// Page the viewport down one screen; reaching the end of a `follow_tail` log re-pins it.
        pub fn pageDown(self: *Self) void {
            _ = self.scrollLines(@intCast(@max(self.last_view_rows, 1)));
        }

        /// The wheel scrolls by lines, for the editor as for the log. A line is one row (one pixel line in the
        /// native look), a page the viewport less a line.
        fn onWheel(c: *Control, ev: pointer.WheelEvent) bool {
            const self: *Self = @fieldParentPtr("control", c);
            const px: i32 = if (c.last_ctx) |lc| (if (lc.pixel != null) @max(lc.line_height, 1) else 1) else 1;
            const d = self.wheel_acc.take(ev.dy, ev.unit, .{
                .per_line = 1,
                .per_page = @intCast(@max(self.last_view_rows, 2) - 1),
                .px_per_unit = px,
            });
            if (d == 0) return false;
            if (self.scrollLines(d)) return true;
            self.wheel_acc.reset();
            return false;
        }

        // ── caret movement ──────────────────────────────────────────────────────────────────────────

        fn measurer(self: *const Self) core.LayoutContext {
            return self.control.last_ctx orelse core.layout.cell;
        }

        /// The width of the caret's row before the caret.
        fn caretX(self: *const Self) u16 {
            const row = self.caretRow();
            return self.measurer().textWidth(self.slice()[row.bs..@min(self.ed.caret, row.be)]);
        }

        /// The cluster boundary in the row at `row` with the largest prefix width `<= x`.
        fn offsetAtX(self: *const Self, row: usize, x: u16) usize {
            const m = self.measurer();
            const rw = self.rowAt(row);
            var it = text_mod.GraphemeIterator.init(self.slice()[rw.start..rw.end]);
            var pos = rw.start;
            var w: u32 = 0;
            while (it.next()) |cl| {
                w += m.textWidth(cl.bytes);
                if (w > x) break;
                pos += cl.bytes.len;
            }
            return pos;
        }

        /// Move the caret to `pos` (a horizontal or absolute move: the column goal is dropped, the view follows the
        /// caret); a repaint when anything changed.
        fn moveCaret(self: *Self, pos: usize, extend: bool) void {
            const was = self.view;
            self.goal_x = null;
            self.end_affinity = null;
            self.view = .caret;
            if (edit.moveTo(&self.ed, pos, extend) or was != .caret) self.control.invalidate(.visual);
        }

        /// Up/Down/page moves by `delta` rows, aiming for the column the run began at. False (nothing changes) when
        /// there is no such row and the move is one row; a page move clamps to the first or last row.
        fn vertical(self: *Self, delta: isize, extend: bool) bool {
            const goal = self.goal_x orelse self.caretX();
            const from = self.caretRow().start;
            const n: usize = @abs(delta);
            const one = n == 1;
            const target: usize = if (delta < 0) blk: {
                if (from == 0 and one) return false;
                break :blk self.rowsBack(from, n);
            } else blk: {
                break :blk self.rowsFwd(from, n) orelse {
                    if (one) return false;
                    break :blk self.rowStart(self.ed.len);
                };
            };
            const was = self.view;
            self.view = .caret;
            self.end_affinity = null;
            const to = self.offsetAtX(target, goal);
            const moved = edit.moveTo(&self.ed, to, extend);
            // A goal at or past a hard-broken row's width lands on the next row's start: keep the caret on this row.
            const trow = self.rowAt(target);
            if (trow.next == to and trow.end == to and to < self.ed.len) {
                self.end_affinity = to;
                self.affinity_w = self.wrapW();
            }
            self.goal_x = goal;
            if (moved or was != .caret) self.control.invalidate(.visual);
            return true;
        }

        // ── keys ────────────────────────────────────────────────────────────────────────────────────

        /// Replace the selection (else nothing at the caret) with `bytes`, notify, and bring the caret into view.
        fn typeBytes(self: *Self, bytes: []const u8) void {
            const r = edit.selection(self.ed) orelse edit.Range{ .lo = self.ed.caret, .hi = self.ed.caret };
            _ = self.apply(r.lo, r.hi, bytes);
            self.view = .caret;
        }

        /// Delete the selection, else one scalar left (`dir < 0`) or right; nothing to delete is a quiet no-op.
        fn deleteKey(self: *Self, dir: i2) void {
            const t = self.slice();
            const c = self.ed.caret;
            const r: edit.Range = if (edit.selection(self.ed)) |s| s else if (dir < 0)
                .{ .lo = unicode.prevScalar(t, c), .hi = c }
            else
                .{ .lo = c, .hi = unicode.nextScalar(t, c, t.len) };
            self.view = .caret;
            if (r.lo == r.hi) return;
            _ = self.apply(r.lo, r.hi, "");
        }

        fn onKeystroke(c: *Control, ks: Keystroke) bool {
            const self: *Self = @fieldParentPtr("control", c);
            self.dropPreedit();
            switch (ks) {
                .text => |cp| {
                    if (self.read_only or !core.isTextScalar(cp)) return false;
                    var enc: [4]u8 = undefined;
                    const bytes = edit.encode(cp, &enc);
                    if (bytes.len == 0) return false;
                    self.typeBytes(bytes);
                    return true;
                },
                .chord => |ch| {
                    const shift = ch.mods.shift;
                    const ctrl_only = ch.mods.eql(.{ .ctrl = true });
                    if (self.read_only) switch (ch.key) {
                        .enter, .backspace, .delete => return false,
                        .x, .v => if (ctrl_only) return false,
                        else => {},
                    };
                    switch (ch.key) {
                        .enter => {
                            self.typeBytes("\n");
                            return true;
                        },
                        .backspace => {
                            self.deleteKey(-1);
                            return true;
                        },
                        .delete => {
                            self.deleteKey(1);
                            return true;
                        },
                        .arrow_left => {
                            if (shift) {
                                self.moveCaret(edit.left(&self.buf, self.ed), true);
                            } else if (edit.selection(self.ed)) |r| {
                                self.moveCaret(r.lo, false);
                            } else if (self.ed.caret == 0) {
                                return false;
                            } else self.moveCaret(edit.left(&self.buf, self.ed), false);
                            return true;
                        },
                        .arrow_right => {
                            if (shift) {
                                self.moveCaret(edit.right(&self.buf, self.ed), true);
                            } else if (edit.selection(self.ed)) |r| {
                                self.moveCaret(r.hi, false);
                            } else if (self.ed.caret >= self.ed.len) {
                                return false;
                            } else self.moveCaret(edit.right(&self.buf, self.ed), false);
                            return true;
                        },
                        .arrow_up => return self.vertical(-1, shift),
                        .arrow_down => return self.vertical(1, shift),
                        .page_up => {
                            _ = self.vertical(-@as(isize, @intCast(@max(self.viewRows() -| 1, 1))), shift);
                            return true;
                        },
                        .page_down => {
                            _ = self.vertical(@intCast(@max(self.viewRows() -| 1, 1)), shift);
                            return true;
                        },
                        .home => {
                            self.moveCaret(if (ch.mods.ctrl) 0 else self.caretRow().start, shift);
                            return true;
                        },
                        .end => {
                            const row = self.caretRow();
                            const to = if (ch.mods.ctrl) self.ed.len else row.end;
                            self.moveCaret(to, shift);
                            // A hard break puts `to` at the next row's start: keep the caret on this row.
                            if (!ch.mods.ctrl and row.next == to and to < self.ed.len) {
                                self.end_affinity = to;
                                self.affinity_w = self.wrapW();
                                self.control.invalidate(.visual);
                            }
                            return true;
                        },
                        .a => {
                            if (!ctrl_only) return false;
                            self.moveCaret(0, false);
                            self.moveCaret(self.ed.len, true);
                            return true;
                        },
                        .c => { // terminal backends intercept this; reachable in tests + native backends
                            if (!ctrl_only) return false;
                            if (self.selRange()) |r| _ = core.clipboard.copy(self.buf[r.lo..r.hi]);
                            return true;
                        },
                        .x => {
                            if (!ctrl_only) return false;
                            if (self.selRange()) |r| {
                                if (core.clipboard.copy(self.buf[r.lo..r.hi])) {
                                    _ = self.apply(r.lo, r.hi, "");
                                    self.view = .caret;
                                }
                            }
                            return true;
                        },
                        .v => {
                            if (!ctrl_only) return false;
                            const clip = core.clipboard.pasteText();
                            if (clip.len > 0) self.typeBytes(clip);
                            return true;
                        },
                        // Tab, Escape: pass through to the FocusRing.
                        else => return false,
                    }
                },
            }
        }

        // ── layout ──────────────────────────────────────────────────────────────────────────────────

        fn measureFn(c: *Control, avail: Size, ctx: core.LayoutContext) Size {
            const self: *const Self = @fieldParentPtr("control", c);
            if (avail.h == 0 or avail.w == 0) return .{ .w = 0, .h = 0 };
            const t = self.slice();
            const pre = self.preedit.slice();
            const k = self.ed.caret;
            // The logical lines as `(start, end)` in the buffer; the caret's carries the composition in place.
            var max_w: u16 = 0;
            var at: usize = 0;
            while (true) {
                const le = edit.lineEnd(t, at);
                const line = t[at..le];
                const w = if (pre.len > 0 and at <= k and k <= le)
                    ctx.textWidth(t[at..k]) +| ctx.textWidth(pre) +| ctx.textWidth(t[k..le])
                else
                    ctx.textWidth(line);
                max_w = @max(max_w, w);
                if (le >= t.len) break;
                at = le + 1;
            }
            // Width: the widest line + the caret glyph, plus the field inset each side under pixel (paintFn
            // starts the text `bevel + pad` in).
            const w: u16 = @min(@max(max_w +| ctx.textWidth("|"), 2) +| 2 *| ctx.fieldInset(), avail.w);
            // Height: one row per wrapped line at that width, plus the field inset above and below under pixel (`nativeLinesH`).
            const caret_w = ctx.textWidth("|");
            // Per logical line, as `rowsOfLine` breaks them: `wrap` also breaks at a `\r`, and "\r\n" over the whole
            // text is one cluster, so wrapping the whole slice would count differently from what is drawn.
            const ww: u16 = @max(1, w -| 2 *| ctx.fieldInset() -| caret_w);
            var rows: u16 = 0;
            at = 0;
            while (true) {
                const le = edit.lineEnd(t, at);
                if (pre.len > 0 and at <= k and k <= le) {
                    rows +|= wrap.extent(&[_][]const u8{ t[at..k], pre, t[k..le] }, ww, ctx).lines;
                } else {
                    rows +|= wrap.extent(&[_][]const u8{t[at..le]}, ww, ctx).lines;
                }
                if (le >= t.len) break;
                at = le + 1;
            }
            const h: u16 = @min(ctx.nativeLinesH(rows, avail.h), avail.h);
            return .{ .w = w, .h = h };
        }

        // ── drawing ─────────────────────────────────────────────────────────────────────────────────

        fn renderFn(c: *const Control, s: *Surface) void {
            const self: *Self = @constCast(@fieldParentPtr("control", c)); // view scratch write (the widgetFn precedent)
            const r = c.rect;
            if (r.w == 0 or r.h == 0) return;
            const end = r.x +| r.w;
            const base: Color = s.theme.ink(.{});
            const focused = c.focusLit(s.host_focused);
            const col: Color = if (focused) s.theme.color(.accent) else base;
            const rows: usize = r.h;
            const top = self.resolveTop(rows);
            self.view_off = self.unkey(top);
            self.last_view_rows = rows;
            const sel = self.selRange();
            const t = self.slice();
            var row = top;
            var i: usize = 0;
            while (i < rows) : (i += 1) {
                const y = r.y +| @as(u16, @intCast(i));
                const rw = self.rowAt(row);
                const bytes = t[rw.bs..self.shownEnd(rw)];
                if (focused) {
                    text_row.renderRow(s, r.x, y, end, col, bytes, rw.bs, self.rowDeco(rw, sel));
                } else {
                    _ = render.drawText(s, r.x, y, end, bytes, col);
                }
                row = rw.next orelse break;
            }
        }

        /// Pixel-paint vtable body (the multi-line native EDIT): a SUNKEN frame around a recessed text region, each
        /// visible row one pixel line apart through `text_row.paintRow` (caret and selection included), a focus ring.
        fn paintFn(c: *const Control, painter_opaque: *anyopaque, rect: Rect, theme: *const Theme) void {
            const self: *Self = @constCast(@fieldParentPtr("control", c)); // view scratch write (the widgetFn precedent)
            const pc = pixel_surface.beginPaint(c, painter_opaque, rect, theme) orelse return;
            const painter = pc.painter;
            const m = pc.m;
            const r = pc.r;

            // 1+2) The recessed field (flat bg fill + SUNKEN frame); `field` is the content rect inside the
            //      bevel + pad.
            const field = painter.sunkenField(r, theme, m, c.style.elevationOr(.recessed));
            const bg_rgba = painter.fill(theme, .bg);

            // 3) The visible rows, inset by the bevel + pad. fg unfocused, accent focused.
            const base: Color = theme.ink(.{});
            const focused = c.focusLit(painter.ps.host_focused);
            const text_color: Color = if (focused) theme.color(.accent) else base;
            const text_rgba = painter.resolveColor(text_color, false);
            const ink = text_row.Ink{
                .text = text_rgba,
                .bg = bg_rgba,
                .sel_fg = painter.ink(theme, .bg),
                .sel_bg = painter.fill(theme, .accent),
                .caret = text_rgba,
            };
            const pad = field.x -| r.x;
            const lh = @as(u32, @max(1, painter.ps.metrics.line_height));
            const x0 = field.x;
            const inner_bottom = r.y +| r.h -| pad;
            const inner_h = field.h;
            const rows: usize = @max(1, inner_h / lh);
            const top = self.resolveTop(rows);
            self.view_off = self.unkey(top);
            self.last_view_rows = rows;
            const sel = self.selRange();
            const t = self.slice();
            var row = top;
            var i: usize = 0;
            while (i < rows) : (i += 1) {
                const ty = r.y +| pad +| @as(u32, @intCast(i)) *| lh;
                if (ty +| lh > inner_bottom) break; // past the inner field
                const rw = self.rowAt(row);
                const deco: text_row.Deco = if (focused) self.rowDeco(rw, sel) else .{};
                text_row.paintRow(painter, x0, ty, t[rw.bs..self.shownEnd(rw)], rw.bs, deco, ink);
                row = rw.next orelse break;
            }

            // 4) Focus ring.
            painter.focusCue(c, theme, r, m);
        }

        // ── construction ────────────────────────────────────────────────────────────────────────────

        /// Initialise with an empty text.
        ///
        /// BY VALUE: costs ~2·`@sizeOf(Self)` of stack in an unoptimised build (the named local plus the return
        /// slot; the caller's assignment temporary is a third copy). `Self` is `cap` bytes plus about 200: fine for
        /// the stock `TextArea` (4 KiB); NOT fine for a big instantiation on a small stack, which uses `initInPlace`.
        pub fn init() Self {
            var self: Self = undefined;
            self.initInPlace();
            return self;
        }

        /// `init`, written straight into `self`: the form a LARGE instantiation must use.
        ///
        /// Assigning the aggregate literal through the pointer makes `self.*` the result location, so nothing
        /// `Self`-sized is materialised on the stack; `init`'s by-value shape puts two copies in its own frame and a
        /// third in its caller's. Measured 2026-09-16 on a ~155 KiB log in a `-Doptimize=debug` build: `init` 310,340 B
        /// and its caller 158,204 B, a 468 KiB chain against Enix's 256 KiB ring-3 stack ceiling; `initInPlace` is 0 B.
        pub fn initInPlace(self: *Self) void {
            self.* = .{
                .control = .{
                    .vtable = &vtable,
                    .role = .field,
                    .on_keystroke = onKeystroke,
                    .on_wheel = onWheel,
                    .native_edit = nativeEditHook,
                },
            };
        }

        /// `Control.native_edit` adapter: the native EDIT's user-typed text (LF; the backend converts) replaces the
        /// whole text through the typed-edit path (`on_change` + `out_sig` fire), cut at `cap` on a scalar boundary,
        /// caret to the end. False when the EDIT already holds what the model holds.
        fn nativeEditHook(c: *Control, txt: []const u8) bool {
            const self: *Self = @fieldParentPtr("control", c);
            if (std.mem.eql(u8, self.slice(), txt)) return false;
            self.dropPreedit();
            _ = self.apply(0, self.ed.len, unicode.cutScalar(txt, cap));
            return true;
        }
    };
}

/// Default TextArea: 4096 bytes.
pub const TextArea = TextAreaTyped(4096);

// ── tests ─────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

fn key(k: Key) Keystroke {
    return Keystroke.key(k);
}
fn ctrl(k: Key) Keystroke {
    return Keystroke.with(k, .{ .ctrl = true });
}
fn shifted(k: Key) Keystroke {
    return Keystroke.with(k, .{ .shift = true });
}
fn typeStr(ta: anytype, s: []const u8) void {
    for (s) |ch| _ = ta.control.keystroke(Keystroke.char(ch));
}

var change_count: u32 = 0;
var last_change_len: usize = 0;
fn countChange(_: *Control, txt: []const u8, _: ?*anyopaque) void {
    change_count += 1;
    last_change_len = txt.len;
}

/// `n` lines "l0".."l{n-1}" in a TextAreaTyped(cap), through setText.
fn fillLines(ta: anytype, n: usize) !void {
    var tmp: [128]u8 = undefined;
    var len: usize = 0;
    for (0..n) |i| {
        const piece = try std.fmt.bufPrint(tmp[len..], "{s}l{d}", .{ if (i == 0) "" else "\n", i });
        len += piece.len;
    }
    try ta.setText(tmp[0..len]);
}

/// Render `ta` into a `w`×`h` cell surface at the origin.
fn renderAt(ta: anytype, s: *Surface, w: u16, h: u16) void {
    ta.control.rect = .{ .x = 0, .y = 0, .w = w, .h = h };
    ta.control.render(s);
}

/// The digit after the "l" on screen row `y` of a 4-wide surface.
fn rowDigit(s: *const Surface, y: u16) u8 {
    return s.at(1, y).glyph()[0];
}

test "acceptsText comes with text_caret, on the caret's row after the text before the caret" {
    var ta = TextAreaTyped(32).init();
    try testing.expect(ta.control.acceptsText());
    try ta.setText("ab\ncde");
    ta.ed.caret = 5; // after "cd"
    ta.control.rect = .{ .x = 3, .y = 5, .w = 10, .h = 4 };
    ta.control.last_ctx = core.layout.cell;
    const r = ta.control.vtable.text_caret.?(&ta.control);
    try testing.expectEqual(@as(u16, 5), r.x); // 3 + "cd"
    try testing.expectEqual(@as(u16, 6), r.y); // row 1
}

test "init is empty, caret 0, one line" {
    const ta = TextArea.init();
    try testing.expectEqualStrings("", ta.slice());
    try testing.expectEqual(@as(usize, 1), ta.lineCount());
    try testing.expectEqual(@as(usize, 0), ta.ed.caret);
    try testing.expectEqualStrings("", ta.lineAt(0).?);
    try testing.expectEqual(@as(?[]const u8, null), ta.lineAt(1));
}

test "lineCount, lineAt and lastLine read the one buffer" {
    var ta = TextAreaTyped(32).init();
    try ta.setText("a\n\nccc");
    try testing.expectEqual(@as(usize, 3), ta.lineCount());
    try testing.expectEqualStrings("a", ta.lineAt(0).?);
    try testing.expectEqualStrings("", ta.lineAt(1).?);
    try testing.expectEqualStrings("ccc", ta.lineAt(2).?);
    try testing.expect(ta.lineAt(3) == null);
    try testing.expectEqualStrings("ccc", ta.lastLine());
    try ta.setText("x\n");
    try testing.expectEqual(@as(usize, 2), ta.lineCount());
    try testing.expectEqualStrings("", ta.lastLine());
}

test "a line longer than any old line_cap fits; capacity is bytes" {
    var ta = TextAreaTyped(64).init();
    ta.on_change = countChange;
    for (0..60) |_| _ = ta.control.keystroke(Keystroke.char('a'));
    try testing.expectEqual(@as(usize, 60), ta.slice().len);
    try testing.expectEqual(@as(usize, 1), ta.lineCount());
    typeStr(&ta, "bbbb");
    try testing.expectEqual(@as(usize, 64), ta.slice().len);
    change_count = 0;
    try testing.expect(ta.control.keystroke(Keystroke.char('c'))); // consumed, refused whole
    try testing.expectEqual(@as(usize, 64), ta.slice().len);
    try testing.expectEqual(@as(u32, 0), change_count);
}

test "Enter and Backspace across lines are one-byte edits" {
    var ta = TextArea.init();
    typeStr(&ta, "ab");
    _ = ta.control.keystroke(key(.arrow_left));
    _ = ta.control.keystroke(key(.enter));
    try testing.expectEqualStrings("a\nb", ta.slice());
    try testing.expectEqual(@as(usize, 2), ta.ed.caret);
    _ = ta.control.keystroke(key(.backspace));
    try testing.expectEqualStrings("ab", ta.slice());
    try testing.expectEqual(@as(usize, 1), ta.ed.caret);
}

test "Backspace and Delete step by scalar; Delete at the end and Backspace at the start are quiet" {
    var ta = TextArea.init();
    ta.on_change = countChange;
    try ta.setText("a€b");
    change_count = 0;
    _ = ta.control.keystroke(key(.arrow_left));
    _ = ta.control.keystroke(key(.backspace)); // deletes the 3-byte scalar
    try testing.expectEqualStrings("ab", ta.slice());
    try testing.expectEqual(@as(usize, 1), ta.ed.caret);
    _ = ta.control.keystroke(key(.delete));
    try testing.expectEqualStrings("a", ta.slice());
    change_count = 0;
    try testing.expect(ta.control.keystroke(key(.delete))); // at the end
    _ = ta.control.keystroke(ctrl(.home));
    try testing.expect(ta.control.keystroke(key(.backspace))); // at the start
    try testing.expectEqual(@as(u32, 0), change_count);
}

test "Left/Right navigate across the line break; the document edges are declined" {
    var ta = TextArea.init();
    try testing.expect(!ta.control.keystroke(key(.arrow_left)));
    try testing.expect(!ta.control.keystroke(key(.arrow_right)));
    try ta.setText("a\nb");
    try testing.expect(!ta.control.keystroke(key(.arrow_right)));
    try testing.expect(ta.control.keystroke(key(.arrow_left)));
    try testing.expect(ta.control.keystroke(key(.arrow_left)));
    try testing.expectEqual(@as(usize, 1), ta.ed.caret); // before the \n
    try testing.expect(ta.control.keystroke(key(.arrow_right)));
    try testing.expectEqual(@as(usize, 2), ta.ed.caret); // start of row 1
}

test "selection spans lines; typing replaces it; copy and paste carry the newline" {
    core.clipboard.clearSlot();
    var ta = TextArea.init();
    try ta.setText("ab\ncd");
    ta.ed.caret = 1;
    try testing.expect(ta.control.keystroke(shifted(.arrow_down)));
    const sel = ta.selRange().?;
    try testing.expectEqual(@as(usize, 1), sel.lo);
    try testing.expectEqual(@as(usize, 4), sel.hi);
    try testing.expect(ta.control.keystroke(ctrl(.c)));
    try testing.expectEqualStrings("b\nc", core.clipboard.pasteText());
    _ = ta.control.keystroke(Keystroke.char('X'));
    try testing.expectEqualStrings("aXd", ta.slice());
    try testing.expect(ta.selRange() == null);
}

test "Ctrl+X cuts when the slot took it, Ctrl+V pastes over the selection, Ctrl+A selects all" {
    core.clipboard.clearSlot();
    var ta = TextArea.init();
    try ta.setText("one\ntwo");
    try testing.expect(ta.control.keystroke(ctrl(.a)));
    try testing.expectEqual(@as(usize, 7), ta.selRange().?.hi);
    try testing.expect(ta.control.keystroke(ctrl(.x)));
    try testing.expectEqualStrings("", ta.slice());
    try testing.expectEqualStrings("one\ntwo", core.clipboard.pasteText());
    try testing.expect(ta.control.keystroke(ctrl(.v)));
    try testing.expectEqualStrings("one\ntwo", ta.slice());
    try testing.expectEqual(@as(usize, 7), ta.ed.caret);
    // A cut the slot refuses (longer than slot_cap) deletes nothing.
    var big = TextAreaTyped(core.clipboard.slot_cap + 16).init();
    var chunk: [core.clipboard.slot_cap + 1]u8 = undefined;
    @memset(&chunk, 'x');
    try big.setText(&chunk);
    _ = big.control.keystroke(ctrl(.a));
    try testing.expect(big.control.keystroke(ctrl(.x)));
    try testing.expectEqual(chunk.len, big.slice().len);
}

test "Up and Down keep the goal column through a short line" {
    var ta = TextArea.init();
    try ta.setText("abcd\nx\nabcd");
    _ = ta.control.keystroke(key(.arrow_up));
    try testing.expectEqual(@as(usize, 6), ta.ed.caret); // after the x
    _ = ta.control.keystroke(key(.arrow_up));
    try testing.expectEqual(@as(usize, 4), ta.ed.caret); // back to column 4
    _ = ta.control.keystroke(key(.arrow_down));
    _ = ta.control.keystroke(key(.arrow_down));
    try testing.expectEqual(@as(usize, 11), ta.ed.caret);
    _ = ta.control.keystroke(key(.arrow_left)); // any other move drops the goal
    _ = ta.control.keystroke(key(.arrow_up));
    try testing.expectEqual(@as(usize, 6), ta.ed.caret);
}

test "Up on the first row and Down on the last are declined" {
    var ta = TextArea.init();
    try testing.expect(!ta.control.keystroke(key(.arrow_up)));
    try testing.expect(!ta.control.keystroke(key(.arrow_down)));
    try ta.setText("a\nb");
    try testing.expect(!ta.control.keystroke(key(.arrow_down)));
    try testing.expect(ta.control.keystroke(key(.arrow_up)));
    try testing.expect(!ta.control.keystroke(key(.arrow_up)));
    try testing.expectEqual(@as(usize, 1), ta.ed.caret); // the declined Up did not move it
}

test "Home/End are row bounds; with Ctrl the document's; Shift extends" {
    var ta = TextArea.init();
    try ta.setText("ab\ncd\nef");
    ta.ed.caret = 4; // between c and d
    _ = ta.control.keystroke(key(.home));
    try testing.expectEqual(@as(usize, 3), ta.ed.caret);
    _ = ta.control.keystroke(key(.end));
    try testing.expectEqual(@as(usize, 5), ta.ed.caret);
    _ = ta.control.keystroke(ctrl(.home));
    try testing.expectEqual(@as(usize, 0), ta.ed.caret);
    _ = ta.control.keystroke(Keystroke.with(.end, .{ .ctrl = true, .shift = true }));
    try testing.expectEqual(@as(usize, 8), ta.ed.caret);
    try testing.expectEqual(@as(usize, 0), ta.selRange().?.lo);
}

test "Tab and Escape are not consumed" {
    var ta = TextArea.init();
    try testing.expect(!ta.control.keystroke(key(.tab)));
    try testing.expect(!ta.control.keystroke(key(.escape)));
}

test "a Private Use scalar is text" {
    var ta = TextArea.init();
    try testing.expect(ta.control.on_keystroke != null);
    try testing.expect(ta.control.keystroke(Keystroke.char(0xF004)));
    try testing.expectEqualStrings("\u{F004}", ta.slice());
}

test "on_change fires on insert, Enter and delete, carrying the text" {
    var ta = TextArea.init();
    ta.on_change = countChange;
    change_count = 0;
    _ = ta.control.keystroke(Keystroke.char('X'));
    try testing.expectEqual(@as(u32, 1), change_count);
    try testing.expectEqual(@as(usize, 1), last_change_len);
    _ = ta.control.keystroke(key(.enter));
    try testing.expectEqual(@as(u32, 2), change_count);
    try testing.expectEqual(@as(usize, 2), last_change_len);
    _ = ta.control.keystroke(key(.backspace));
    try testing.expectEqual(@as(u32, 3), change_count);
}

test "setText over capacity is error.TooLong and changes nothing" {
    var ta = TextAreaTyped(4).init();
    try ta.setText("ab\nc");
    try testing.expectError(error.TooLong, ta.setText("abcde"));
    try testing.expectEqualStrings("ab\nc", ta.slice());
    try testing.expectEqual(@as(usize, 4), ta.ed.caret);
}

test "setText notifies once, puts the caret at the end and the view on the caret" {
    var ta = TextAreaTyped(32).init();
    ta.on_change = countChange;
    try ta.setText("old\nolder");
    ta.view = .free;
    ta.view_off = 4;
    change_count = 0;
    try ta.setText("\nb");
    try testing.expectEqual(@as(u32, 1), change_count);
    try testing.expectEqualStrings("\nb", ta.slice()); // a leading empty line survives
    try testing.expectEqual(@as(usize, 2), ta.lineCount());
    try testing.expectEqual(@as(usize, 2), ta.ed.caret);
    try testing.expectEqual(@as(usize, 0), ta.view_off);
    try testing.expect(ta.view == .caret);
}

test "appendLine of a line from the evicted head keeps a hand-scrolled view on its logical line" {
    var ta = TextAreaTyped(16).init();
    try ta.setText("aaaaaa\nb\nc\nd");
    ta.view = .free;
    ta.view_off = 9; // the "c" line
    ta.appendLine(ta.slice()[2..6]); // "aaaa", from inside the evicted "aaaaaa\n"
    try testing.expectEqualStrings("b\nc\nd\naaaa", ta.slice());
    try testing.expectEqual(@as(usize, 2), ta.view_off); // "c", not "d"
}

test "appendLine fills, grows and evicts the oldest whole lines by bytes" {
    var ta = TextAreaTyped(8).init();
    ta.appendLine("aaa");
    ta.appendLine("bbb");
    try testing.expectEqualStrings("aaa\nbbb", ta.slice());
    ta.appendLine("cc"); // 7 + 1 + 2 > 8: "aaa" goes
    try testing.expectEqualStrings("bbb\ncc", ta.slice());
    ta.appendLine("01234567890"); // cut to 8 bytes, which fit only alone
    try testing.expectEqualStrings("01234567", ta.slice());
    var small = TextAreaTyped(16).init();
    small.appendLine("a"); // fills the fresh text: no phantom blank row above the first entry
    try testing.expectEqual(@as(usize, 1), small.lineCount());
    small.appendLine("b");
    small.appendLine("c");
    try testing.expectEqual(@as(usize, 3), small.lineCount());
    try testing.expectEqualStrings("c", small.lastLine());
}

test "appendLine evicts whole lines by bytes and notifies once per call" {
    var ta = TextAreaTyped(8).init();
    ta.on_change = countChange;
    change_count = 0;
    ta.appendLine("aaa");
    ta.appendLine("bbb");
    ta.appendLine("cc"); // one eviction
    ta.appendLine("01234567890"); // two evictions
    try testing.expectEqual(@as(u32, 4), change_count);
    try testing.expectEqualStrings("01234567", ta.slice());
    change_count = 0;
    var empty = TextAreaTyped(8).init();
    empty.on_change = countChange;
    empty.appendLine(""); // nothing changed
    try testing.expectEqual(@as(u32, 0), change_count);
}

test "appendLine does not move a caret the reader placed, nor drop their selection; a caret at the end follows" {
    var ta = TextArea.init();
    try ta.setText("ab\ncd");
    ta.ed.anchor = 0;
    ta.ed.caret = 1;
    ta.appendLine("ef");
    try testing.expectEqualStrings("ab\ncd\nef", ta.slice());
    try testing.expectEqual(@as(usize, 1), ta.ed.caret);
    try testing.expectEqual(@as(?usize, 0), ta.ed.anchor);
    var tail = TextArea.init();
    try tail.setText("ab");
    tail.appendLine("cd");
    try testing.expectEqual(tail.ed.len, tail.ed.caret);
    try testing.expect(tail.ed.anchor == null);
    // Eviction slides a placed caret with its text.
    var small = TextAreaTyped(8).init();
    small.appendLine("aaa");
    small.appendLine("bbb");
    small.ed.caret = 5; // inside "bbb"
    small.appendLine("cc"); // "aaa\n" goes
    try testing.expectEqual(@as(usize, 1), small.ed.caret);
}

// ── the viewport ────────────────────────────────────────────────────────────────────────────────

test "follow_tail log: the render shows the last rows that fit; the editor with the caret at the top shows the first" {
    var ta = TextAreaTyped(64).init();
    ta.follow_tail = true;
    for ([_][]const u8{ "l0", "l1", "l2", "l3", "l4" }) |l| ta.appendLine(l);
    var s = try Surface.init(testing.allocator, 4, 3);
    defer s.deinit(testing.allocator);
    renderAt(&ta, &s, 4, 3); // 3 rows, 5 lines, caret at the end: l2..l4
    try testing.expectEqual(@as(u8, '2'), rowDigit(&s, 0));
    try testing.expectEqual(@as(u8, '3'), rowDigit(&s, 1));
    try testing.expectEqual(@as(u8, '4'), rowDigit(&s, 2));
    _ = ta.control.keystroke(ctrl(.home));
    renderAt(&ta, &s, 4, 3);
    try testing.expectEqual(@as(u8, '0'), rowDigit(&s, 0));
}

test "PageUp/PageDown page a follow_tail window; reaching the end re-pins it" {
    var ta = TextAreaTyped(64).init();
    ta.follow_tail = true;
    for ([_][]const u8{ "l0", "l1", "l2", "l3", "l4", "l5", "l6" }) |l| ta.appendLine(l);
    var s = try Surface.init(testing.allocator, 4, 3);
    defer s.deinit(testing.allocator);
    renderAt(&ta, &s, 4, 3); // l4..l6, and the page is 3 rows
    try testing.expectEqual(@as(u8, '4'), rowDigit(&s, 0));
    ta.pageUp(); // l1..l3
    renderAt(&ta, &s, 4, 3);
    try testing.expectEqual(@as(u8, '1'), rowDigit(&s, 0));
    try testing.expectEqual(@as(u8, '3'), rowDigit(&s, 2));
    ta.pageUp(); // clamped at the first line
    renderAt(&ta, &s, 4, 3);
    try testing.expectEqual(@as(u8, '0'), rowDigit(&s, 0));
    ta.pageUp(); // already there
    renderAt(&ta, &s, 4, 3);
    try testing.expectEqual(@as(u8, '0'), rowDigit(&s, 0));
    ta.pageDown();
    ta.pageDown(); // past the end: pinned to the tail again
    try testing.expect(ta.view == .tail);
    ta.appendLine("l7"); // so an arrival is visible
    renderAt(&ta, &s, 4, 3);
    try testing.expectEqual(@as(u8, '7'), rowDigit(&s, 2));
}

test "a paged-up reader keeps their first line when older lines are evicted beneath the anchor" {
    var ta = TextAreaTyped(12).init();
    ta.follow_tail = true;
    for ([_][]const u8{ "a", "b", "c", "d", "e", "f" }) |l| ta.appendLine(l); // 11 bytes
    var s = try Surface.init(testing.allocator, 4, 2);
    defer s.deinit(testing.allocator);
    renderAt(&ta, &s, 4, 2); // e, f
    ta.pageUp(); // c, d
    renderAt(&ta, &s, 4, 2);
    try testing.expectEqualStrings("c", s.at(0, 0).glyph());
    ta.appendLine("g"); // "a" is evicted beneath the anchor
    renderAt(&ta, &s, 4, 2);
    try testing.expectEqualStrings("c", s.at(0, 0).glyph());
    try testing.expectEqualStrings("d", s.at(0, 1).glyph());
}

test "a paged-up view whose anchor line is evicted clamps to the oldest line held" {
    var ta = TextAreaTyped(7).init();
    ta.follow_tail = true;
    for ([_][]const u8{ "a", "b", "c", "d" }) |l| ta.appendLine(l); // "a\nb\nc\nd" is 7 bytes
    var s = try Surface.init(testing.allocator, 4, 2);
    defer s.deinit(testing.allocator);
    renderAt(&ta, &s, 4, 2); // c, d
    ta.pageUp(); // a, b
    renderAt(&ta, &s, 4, 2);
    try testing.expectEqualStrings("a", s.at(0, 0).glyph());
    ta.appendLine("e"); // "a" drops
    renderAt(&ta, &s, 4, 2);
    try testing.expectEqualStrings("b", s.at(0, 0).glyph());
    try testing.expectEqualStrings("c", s.at(0, 1).glyph());
}

test "a paged-up view STAYS PUT under arrivals: the anchored line does not move (01M00N960)" {
    var ta = TextAreaTyped(128).init();
    ta.follow_tail = true;
    for ([_][]const u8{ "l0", "l1", "l2", "l3", "l4", "l5" }) |l| ta.appendLine(l);
    var s = try Surface.init(testing.allocator, 4, 3);
    defer s.deinit(testing.allocator);
    renderAt(&ta, &s, 4, 3); // l3..l5
    ta.pageUp(); // l0..l2
    renderAt(&ta, &s, 4, 3);
    try testing.expectEqual(@as(u8, '0'), rowDigit(&s, 0));
    for ([_][]const u8{ "l6", "l7", "l8", "l9" }) |l| {
        ta.appendLine(l);
        renderAt(&ta, &s, 4, 3);
        try testing.expectEqual(@as(u8, '0'), rowDigit(&s, 0)); // stayed put
        try testing.expectEqual(@as(u8, '2'), rowDigit(&s, 2)); // and so did the bottom
    }
    // Back at the end the arrivals are visible again (the paired negative).
    while (ta.view != .tail) ta.pageDown();
    ta.appendLine("lA");
    renderAt(&ta, &s, 4, 3);
    try testing.expectEqual(@as(u8, 'A'), rowDigit(&s, 2));
}

test "the viewport follows the caret" {
    var ta = TextAreaTyped(128).init();
    try fillLines(&ta, 10);
    var s = try Surface.init(testing.allocator, 4, 3);
    defer s.deinit(testing.allocator);
    _ = ta.control.keystroke(ctrl(.end));
    renderAt(&ta, &s, 4, 3);
    try testing.expectEqual(@as(u8, '7'), rowDigit(&s, 0));
    try testing.expectEqual(@as(u8, '9'), rowDigit(&s, 2));
    _ = ta.control.keystroke(ctrl(.home));
    renderAt(&ta, &s, 4, 3);
    try testing.expectEqual(@as(u8, '0'), rowDigit(&s, 0));
    _ = ta.control.keystroke(key(.page_down)); // two rows
    _ = ta.control.keystroke(key(.page_down));
    renderAt(&ta, &s, 4, 3);
    try testing.expectEqual(@as(usize, 4), ta.rowStart(ta.ed.caret) / 3); // the caret is on l4
    try testing.expectEqual(@as(u8, '2'), rowDigit(&s, 0)); // l2..l4: the caret's row is the last visible
    try testing.expectEqual(@as(u8, '4'), rowDigit(&s, 2));
}

test "the wheel scrolls an editor and typing brings the caret back" {
    var ta = TextAreaTyped(128).init();
    try fillLines(&ta, 10);
    var s = try Surface.init(testing.allocator, 4, 3);
    defer s.deinit(testing.allocator);
    _ = ta.control.keystroke(ctrl(.home));
    renderAt(&ta, &s, 4, 3);
    try testing.expect(ta.control.on_wheel.?(&ta.control, .{ .dy = 240 })); // two lines
    renderAt(&ta, &s, 4, 3);
    try testing.expectEqual(@as(u8, '2'), rowDigit(&s, 0));
    _ = ta.control.keystroke(Keystroke.char('z')); // at the caret, off screen
    renderAt(&ta, &s, 4, 3);
    try testing.expectEqualStrings("z", s.at(0, 0).glyph()); // the caret's row (l0) is visible again
}

test "wheel: a log pages by lines, pins at the tail, declines at the ends" {
    var ta = TextAreaTyped(128).init();
    ta.follow_tail = true;
    var names: [10][2]u8 = undefined;
    for (&names, 0..) |*n, i| {
        n.* = .{ 'l', '0' + @as(u8, @intCast(i)) };
        ta.appendLine(n);
    }
    var s = try Surface.init(testing.allocator, 4, 3);
    defer s.deinit(testing.allocator);
    renderAt(&ta, &s, 4, 3); // l7..l9
    const wheel = ta.control.on_wheel.?;
    try testing.expect(!wheel(&ta.control, .{ .dy = 360 })); // at the tail: nothing later
    try testing.expect(wheel(&ta.control, .{ .dy = -360 })); // one detent: l4..l6
    renderAt(&ta, &s, 4, 3);
    try testing.expectEqual(@as(u8, '4'), rowDigit(&s, 0));
    try testing.expect(wheel(&ta.control, .{ .dy = 120 })); // one line down
    renderAt(&ta, &s, 4, 3);
    try testing.expectEqual(@as(u8, '5'), rowDigit(&s, 0));
    ta.appendLine("l10"); // an arrival does not move a paged-up reader
    renderAt(&ta, &s, 4, 3);
    try testing.expectEqual(@as(u8, '5'), rowDigit(&s, 0));
    try testing.expect(wheel(&ta.control, .{ .dy = 1200 })); // to the tail
    try testing.expect(ta.view == .tail);
    try testing.expect(wheel(&ta.control, .{ .dy = -12000 })); // to the first line
    renderAt(&ta, &s, 4, 3);
    try testing.expectEqual(@as(u8, '0'), rowDigit(&s, 0));
    try testing.expect(!wheel(&ta.control, .{ .dy = -120 }));
}

test "read_only refuses edits on the software face, allows selection and copy" {
    core.clipboard.clearSlot();
    var ta = TextArea.init();
    try ta.setText("ab");
    ta.read_only = true;
    core.clipboard.clearSlot();
    _ = core.clipboard.copy("zz");
    try testing.expect(!ta.control.keystroke(Keystroke.char('x')));
    try testing.expect(!ta.control.keystroke(key(.enter)));
    try testing.expect(!ta.control.keystroke(key(.backspace)));
    try testing.expect(!ta.control.keystroke(key(.delete)));
    try testing.expect(!ta.control.keystroke(ctrl(.v)));
    _ = ta.control.keystroke(shifted(.arrow_left));
    try testing.expect(!ta.control.keystroke(ctrl(.x)));
    try testing.expectEqualStrings("ab", ta.slice());
    try testing.expect(ta.control.keystroke(ctrl(.c)));
    try testing.expectEqualStrings("b", core.clipboard.pasteText());
    try testing.expect(ta.control.keystroke(key(.arrow_left))); // movement works
}

// ── reactivity ──────────────────────────────────────────────────────────────────────────────────

test "out_sig is the live text and notifies on a same-length change" {
    var sig = Signal([]const u8).init("");
    var ta = TextArea.init();
    ta.bindOutput(&sig);
    typeStr(&ta, "ab");
    try testing.expectEqualStrings("ab", sig.get());
    var watcher = TextArea.init();
    try sig.subscribe(&watcher.control, .visual);
    watcher.control.needs_render = false;
    _ = ta.control.keystroke(shifted(.arrow_left));
    _ = ta.control.keystroke(Keystroke.char('c')); // "ab" -> "ac": same length, other bytes
    try testing.expectEqualStrings("ac", sig.get());
    try testing.expect(watcher.control.needs_render); // the subscriber was told (the live slice reads right either way)
    _ = ta.control.keystroke(key(.enter));
    _ = ta.control.keystroke(Keystroke.char('Y'));
    try testing.expectEqualStrings("ac\nY", sig.get());
    try testing.expect(sig.get().ptr == ta.slice().ptr); // the live buffer, not a copy
}

test "out_sig follows an eviction that keeps the length" {
    var sig = Signal([]const u8).init("");
    var ta = TextAreaTyped(8).init();
    ta.bindOutput(&sig);
    ta.appendLine("aa");
    ta.appendLine("bb");
    ta.appendLine("cc");
    try testing.expectEqualStrings("aa\nbb\ncc", sig.get());
    var watcher = TextArea.init();
    try sig.subscribe(&watcher.control, .visual);
    watcher.control.needs_render = false;
    ta.appendLine("dd"); // drops "aa": the same length, other bytes
    try testing.expectEqualStrings("bb\ncc\ndd", sig.get());
    try testing.expect(watcher.control.needs_render);
}

test "out_sig: an external write is reconciled even when the edit reports unchanged" {
    var sig = Signal([]const u8).init("");
    var ta = TextArea.init();
    ta.bindOutput(&sig);
    typeStr(&ta, "ab");
    sig.value = "zzz"; // an outside writer re-points the signal
    ta.notify(.unchanged);
    try testing.expectEqualStrings("ab", sig.get());
}

test "a rejected edit notifies nothing" {
    var sig = Signal([]const u8).init("");
    var ta = TextAreaTyped(2).init();
    ta.bindOutput(&sig);
    ta.on_change = countChange;
    typeStr(&ta, "ab");
    change_count = 0;
    _ = ta.control.keystroke(Keystroke.char('c'));
    try testing.expectEqual(@as(u32, 0), change_count);
    try testing.expectEqualStrings("ab", sig.get());
}

// ── native face ─────────────────────────────────────────────────────────────────────────────────

test "role, focusable, WidgetKind.textarea" {
    var ta = TextArea.init();
    try testing.expectEqual(core.Role.field, ta.control.role);
    try testing.expect(ta.control.takesKeys());
    const wgt = ta.control.nativeWidget().?;
    try testing.expectEqual(core.WidgetKind.textarea, wgt.kind());
}

test "widget text is LF" {
    var ta = TextArea.init();
    typeStr(&ta, "AB");
    _ = ta.control.keystroke(key(.enter));
    typeStr(&ta, "C");
    const wgt = ta.control.nativeWidget().?;
    try testing.expectEqualStrings("AB\nC", wgt.text);
    ta.follow_tail = true;
    ta.read_only = true;
    const w2 = ta.control.nativeWidget().?;
    try testing.expect(w2.payload.textarea.follow_tail and w2.payload.textarea.read_only);
}

test "nativeEditHook returns false for the text it already holds, loads and notifies otherwise" {
    var ta = TextAreaTyped(8).init();
    ta.on_change = countChange;
    try ta.setText("one");
    change_count = 0;
    const hook = ta.control.native_edit.?;
    try testing.expect(!hook(&ta.control, "one"));
    try testing.expectEqual(@as(u32, 0), change_count);
    try testing.expect(hook(&ta.control, "two\nx"));
    try testing.expectEqualStrings("two\nx", ta.slice());
    try testing.expectEqual(@as(u32, 1), change_count);
    try testing.expectEqual(@as(usize, 5), ta.ed.caret);
    try testing.expect(hook(&ta.control, "0123456789")); // cut at the capacity
    try testing.expectEqualStrings("01234567", ta.slice());
}

// A LARGE instantiation in caller-owned static storage: the chat log's geometry. Static, not a test local, so the
// test exercises the real usage: storage that already exists, initialised through a pointer.
const BigLog = TextAreaTyped(51200);
var big_log: BigLog = undefined;

test "initInPlace initialises caller-owned storage to exactly init()'s state, at any size" {
    // The storage is genuinely uninitialised before the call (poisoned to a state init() can never produce).
    big_log.ed = .{ .len = 0xDEAD, .caret = 0xBEEF, .anchor = 3 };
    big_log.view_off = 0xF00D;
    big_log.control.role = .list;

    big_log.initInPlace();

    const stock = TextArea.init();
    try testing.expectEqual(stock.ed, big_log.ed);
    try testing.expectEqual(stock.view_off, big_log.view_off);
    try testing.expect(stock.view == big_log.view);
    try testing.expectEqual(stock.goal_x, big_log.goal_x);
    try testing.expectEqual(stock.follow_tail, big_log.follow_tail);
    try testing.expectEqual(stock.read_only, big_log.read_only);
    try testing.expectEqual(stock.control.role, big_log.control.role);
    try testing.expectEqualStrings("", big_log.slice());
    big_log.appendLine("hello"); // a working control afterwards, not merely a zeroed one
    try testing.expectEqualStrings("hello", big_log.slice());
}

// ── measure and the two faces ───────────────────────────────────────────────────────────────────

test "measures height = line count, width = widest line + 1 caret" {
    var ta = TextArea.init();
    typeStr(&ta, "AB");
    _ = ta.control.keystroke(key(.enter));
    typeStr(&ta, "C");
    const d = ta.control.measure(.{ .w = 40, .h = 20 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 2), d.h);
    try testing.expectEqual(@as(u16, 3), d.w);
    const z = ta.control.measure(.{ .w = 0, .h = 20 }, core.layout.cell);
    try testing.expectEqual(@as(u16, 0), z.h);
}

test "cell render: all rows, and the caret on its row when focused (ab|c)" {
    const restore = core.glyphs.force(.ascii7);
    defer restore.restore();
    var ta = TextArea.init();
    typeStr(&ta, "Hi");
    _ = ta.control.keystroke(key(.enter));
    typeStr(&ta, "J");
    _ = ta.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    ta.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 5 });
    var s = try Surface.init(testing.allocator, 20, 5);
    defer s.deinit(testing.allocator);
    ta.control.focused = true;
    ta.control.render(&s);
    try testing.expectEqualStrings("H", s.at(0, 0).glyph());
    try testing.expectEqualStrings("i", s.at(1, 0).glyph());
    try testing.expectEqualStrings(" ", s.at(2, 0).glyph()); // no caret on row 0
    try testing.expectEqualStrings("J", s.at(0, 1).glyph());
    try testing.expectEqualStrings("|", s.at(1, 1).glyph());
}

test "cell and pixel: abc with the caret before c reads ab|c, and the pixel caret x is the width of ab" {
    var ta = TextArea.init();
    try ta.setText("abc");
    _ = ta.control.keystroke(key(.arrow_left));
    ta.control.rect = .{ .x = 0, .y = 0, .w = 10, .h = 2 };
    ta.control.focused = true;
    var s = try Surface.init(testing.allocator, 10, 2);
    defer s.deinit(testing.allocator);
    ta.control.render(&s);
    try testing.expectEqualStrings("a", s.at(0, 0).glyph());
    try testing.expectEqualStrings("b", s.at(1, 0).glyph());
    try testing.expectEqualStrings("|", s.at(2, 0).glyph());
    try testing.expectEqualStrings("c", s.at(3, 0).glyph());
    const pm = core.PixelMetrics{};
    const ctx = pixel_surface.layoutContextNative(pixel_surface.font8x8_metrics, &pm);
    ta.control.last_ctx = ctx;
    ta.control.rect = .{ .x = 0, .y = 0, .w = 100, .h = 50 };
    const r = ta.control.vtable.text_caret.?(&ta.control);
    try testing.expectEqual(ctx.fieldInset() + ctx.textWidth("ab"), r.x);
    try testing.expectEqual(ctx.fieldInset(), r.y);
}

test "the cell face ignores nothing: an unfocused area draws its text without a caret" {
    const restore = core.glyphs.force(.ascii7);
    defer restore.restore();
    var ta = TextArea.init();
    typeStr(&ta, "Hi");
    _ = ta.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    ta.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 5 });
    var s = try Surface.init(testing.allocator, 20, 5);
    defer s.deinit(testing.allocator);
    ta.control.render(&s);
    try testing.expectEqualStrings("H", s.at(0, 0).glyph());
    try testing.expectEqualStrings("i", s.at(1, 0).glyph());
    try testing.expectEqualStrings(" ", s.at(2, 0).glyph());
}

// ── native pixel paint ──────────────────────────────────────────────────────────────────────────

const PixelSurface = pixel_surface.PixelSurface;
const Rgba = pixel_surface.Rgba;

test "native paint: a SUNKEN frame, shadow top/left and lit bottom/right" {
    var ps = try PixelSurface.init(testing.allocator, 64, 48);
    defer ps.deinit(testing.allocator);
    var ta = TextArea.init();
    typeStr(&ta, "A");
    ta.control.rect = .{ .x = 0, .y = 0, .w = 64, .h = 48 };
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 64, .h = 48 });
    ta.control.paint(&painter, ta.control.rect, &pxt.native_theme);

    const light = pxt.rgbaOf(.cyan, false);
    const shadow = pixel_surface.shade(light, pixel_surface.bevel_shadow_pct);
    try testing.expectEqual(shadow, ps.get(0, 0));
    try testing.expectEqual(light, ps.get(63, 47));
}

test "native paint: the tail window engages when the caret is at the end of lines that exceed the field" {
    // Paint divergence between a caret at the end (tail window) and at the start (top window) on one content.
    var ta = TextAreaTyped(128).init();
    ta.control.rect = .{ .x = 0, .y = 0, .w = 64, .h = 48 };
    for ([_][]const u8{ "a", "b", "c", "d", "e", "f", "g", "h", "i", "j" }) |l| ta.appendLine(l);

    var ps_top = try PixelSurface.init(testing.allocator, 64, 48);
    defer ps_top.deinit(testing.allocator);
    var p1 = PixelPainter.init(&ps_top, .{ .x = 0, .y = 0, .w = 64, .h = 48 });
    _ = ta.control.keystroke(ctrl(.home));
    ta.control.paint(&p1, ta.control.rect, &pxt.native_theme);

    var ps_tail = try PixelSurface.init(testing.allocator, 64, 48);
    defer ps_tail.deinit(testing.allocator);
    var p2 = PixelPainter.init(&ps_tail, .{ .x = 0, .y = 0, .w = 64, .h = 48 });
    _ = ta.control.keystroke(ctrl(.end));
    ta.control.paint(&p2, ta.control.rect, &pxt.native_theme);

    var differs = false;
    for (ps_top.pixels, ps_tail.pixels) |a, b| {
        if (a != b) differs = true;
    }
    try testing.expect(differs);
}

test "native paint: a cell-only theme (pixel == null) does not engage, no crash" {
    var ps = try PixelSurface.init(testing.allocator, 64, 48);
    defer ps.deinit(testing.allocator);
    var ta = TextArea.init();
    ta.control.rect = .{ .x = 0, .y = 0, .w = 64, .h = 48 };
    try testing.expect(!ta.control.paintEngages(&pxt.cell_only_theme));
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 64, .h = 48 });
    ta.control.paint(&painter, ta.control.rect, &pxt.cell_only_theme);
    for (ps.pixels) |p| try testing.expectEqual(@as(Rgba, 0), p);
}

test "native paint: the cell render is unchanged (dual-mode invariant)" {
    const restore = core.glyphs.force(.ascii7);
    defer restore.restore();
    var ta = TextArea.init();
    typeStr(&ta, "Hi");
    _ = ta.control.measure(.{ .w = 20, .h = 5 }, core.layout.cell);
    ta.control.arrange(.{ .x = 0, .y = 0, .w = 20, .h = 5 });
    var s = try Surface.init(testing.allocator, 20, 5);
    defer s.deinit(testing.allocator);
    ta.control.render(&s);
    try testing.expectEqualStrings("H", s.at(0, 0).glyph());
    try testing.expectEqualStrings("i", s.at(1, 0).glyph());
}

test "native: the measured height is nativeLinesH, so all 3 lines paint inside the rect (01M970B8R)" {
    var ta = TextArea.init();
    try ta.setText("one\ntwo\nthree");
    const pm = core.PixelMetrics{};
    const ctx = pixel_surface.layoutContextNative(pixel_surface.font8x8_metrics, &pm);
    const d = ta.control.measure(.{ .w = 200, .h = 200 }, ctx);
    try testing.expectEqual(ctx.nativeLinesH(3, 200), d.h);
    try testing.expect(d.w >= ctx.textWidth("three") + 2 * ctx.fieldInset());
    ta.control.arrange(.{ .x = 0, .y = 0, .w = d.w, .h = d.h });
    var ps = try PixelSurface.init(testing.allocator, 200, 100);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 200, .h = 100 });
    ta.control.paint(&painter, ta.control.rect, &pxt.native_theme);
    try testing.expectEqual(@as(usize, 3), ta.last_view_rows); // every line fits the inner field
    try testing.expectEqual(@as(usize, 0), ta.view_off);
    try testing.expectEqual(@as(u16, 3), ta.control.measure(.{ .w = 40, .h = 40 }, core.layout.cell).h);
}

// ── soft wrap (01M972P6V) ───────────────────────────────────────────────────────────────────────

/// Screen row `y` of `s`, `w` cells, trailing blanks trimmed, into `buf`.
fn rowStr(s: *const Surface, y: u16, w: u16, buf: []u8) []const u8 {
    var n: usize = 0;
    var x: u16 = 0;
    while (x < w) : (x += 1) {
        const g = s.at(x, y).glyph();
        @memcpy(buf[n..][0..g.len], g);
        n += g.len;
    }
    return std.mem.trimEnd(u8, buf[0..n], " ");
}

/// A cell-face TextArea of `txt` laid out in a `w`×`h` rect (so `last_ctx` is set and wrapping is on).
fn wrapped(comptime cap: usize, ta: *TextAreaTyped(cap), txt: []const u8, w: u16, h: u16) !void {
    try ta.setText(txt);
    ta.control.last_ctx = core.layout.cell;
    ta.control.rect = .{ .x = 0, .y = 0, .w = w, .h = h };
}

test "a long line wraps to the field width on the cell face" {
    var ta = TextAreaTyped(128).init();
    try wrapped(128, &ta, "aaaa bbbb cccc", 6, 4);
    var s = try Surface.init(testing.allocator, 6, 4);
    defer s.deinit(testing.allocator);
    ta.control.render(&s);
    var b: [32]u8 = undefined;
    try testing.expectEqualStrings("aaaa", rowStr(&s, 0, 6, &b));
    try testing.expectEqualStrings("bbbb", rowStr(&s, 1, 6, &b));
    try testing.expectEqualStrings("cccc", rowStr(&s, 2, 6, &b));
    try testing.expectEqualStrings("", rowStr(&s, 3, 6, &b));
}

test "the pixel face wraps at the same breaks" {
    var ta = TextAreaTyped(128).init();
    try ta.setText("aaaa bbbb cccc");
    const pm = core.PixelMetrics{};
    const ctx = pixel_surface.layoutContextNative(pixel_surface.font8x8_metrics, &pm);
    ta.control.last_ctx = ctx;
    const inner = ctx.textWidth("aaaaa") + ctx.textWidth("|");
    const lh = ctx.line_height;
    ta.control.rect = .{ .x = 0, .y = 0, .w = inner + 2 * ctx.fieldInset(), .h = 3 * lh + 2 * ctx.fieldInset() };
    try testing.expectEqual(@as(usize, 9), ta.rowEnd(5));
    try testing.expectEqual(@as(?usize, 10), ta.rowNext(5));
    var ps = try PixelSurface.init(testing.allocator, 100, 100);
    defer ps.deinit(testing.allocator);
    var painter = PixelPainter.init(&ps, .{ .x = 0, .y = 0, .w = 100, .h = 100 });
    ta.control.paint(&painter, ta.control.rect, &pxt.native_theme);
    const bg = pxt.rgbaOf(.black, false);
    const pad = ctx.fieldInset();
    var inked: usize = 0;
    for (0..3) |i| {
        const y0: u16 = @intCast(pad + i * lh);
        var any = false;
        for (y0..y0 + lh) |y| {
            for (pad..pad + inner) |x| {
                if (ps.get(@intCast(x), @intCast(y)) != bg) any = true;
            }
        }
        if (any) inked += 1;
    }
    try testing.expectEqual(@as(usize, 3), inked);
}

test "Down moves one visual row inside one logical line and keeps the goal column" {
    var ta = TextAreaTyped(128).init();
    try wrapped(128, &ta, "aaaa bbbb cccc", 6, 4);
    ta.ed.caret = 2;
    try testing.expect(ta.control.keystroke(key(.arrow_down)));
    try testing.expectEqual(@as(usize, 7), ta.ed.caret);
    try testing.expect(ta.control.keystroke(key(.arrow_down)));
    try testing.expectEqual(@as(usize, 12), ta.ed.caret);
    try testing.expect(!ta.control.keystroke(key(.arrow_down)));
    try testing.expect(ta.control.keystroke(key(.arrow_up)));
    try testing.expectEqual(@as(usize, 7), ta.ed.caret);
}

test "Home and End are row bounds; Ctrl+Home/End the document's" {
    var ta = TextAreaTyped(128).init();
    try wrapped(128, &ta, "aaaa bbbb cccc", 6, 4);
    ta.ed.caret = 7;
    _ = ta.control.keystroke(key(.home));
    try testing.expectEqual(@as(usize, 5), ta.ed.caret);
    ta.ed.caret = 7;
    _ = ta.control.keystroke(key(.end));
    try testing.expectEqual(@as(usize, 9), ta.ed.caret);
    _ = ta.control.keystroke(ctrl(.home));
    try testing.expectEqual(@as(usize, 0), ta.ed.caret);
    _ = ta.control.keystroke(ctrl(.end));
    try testing.expectEqual(@as(usize, 14), ta.ed.caret);
}

test "a caret at a soft break is drawn at the start of the next row, once" {
    const restore = core.glyphs.force(.ascii7);
    defer restore.restore();
    var ta = TextAreaTyped(128).init();
    try wrapped(128, &ta, "aaaa bbbb cccc", 6, 4);
    ta.ed.caret = 5;
    ta.control.focused = true;
    var s = try Surface.init(testing.allocator, 6, 4);
    defer s.deinit(testing.allocator);
    ta.control.render(&s);
    var b: [32]u8 = undefined;
    try testing.expectEqualStrings("aaaa", rowStr(&s, 0, 6, &b));
    try testing.expectEqualStrings("|bbbb", rowStr(&s, 1, 6, &b));
    try testing.expectEqualStrings("cccc", rowStr(&s, 2, 6, &b));
}

test "End on a hard-broken row keeps the caret on that row" {
    const restore = core.glyphs.force(.ascii7);
    defer restore.restore();
    var ta = TextAreaTyped(128).init();
    try wrapped(128, &ta, "abcdefghij", 6, 4); // wide field 6 wraps at 5 cells: "abcde" / "fghij"
    ta.control.focused = true;
    ta.ed.caret = 2;
    var s = try Surface.init(testing.allocator, 6, 4);
    defer s.deinit(testing.allocator);
    var b: [32]u8 = undefined;
    _ = ta.control.keystroke(key(.end));
    try testing.expectEqual(@as(usize, 5), ta.ed.caret);
    ta.control.render(&s);
    try testing.expectEqualStrings("abcde|", rowStr(&s, 0, 6, &b));
    try testing.expectEqualStrings("fghij", rowStr(&s, 1, 6, &b));
    try testing.expectEqual(@as(u16, 0), ta.control.vtable.text_caret.?(&ta.control).y);
    // Down goes to the next row; Home from the end of row 0 goes to row 0's start.
    _ = ta.control.keystroke(key(.home));
    try testing.expectEqual(@as(usize, 0), ta.ed.caret);
    // A plain move to the same offset has no affinity: the caret is at the start of the next row.
    ta.ed.caret = 5;
    @memset(s.cells, .{});
    ta.control.render(&s);
    try testing.expectEqualStrings("abcde", rowStr(&s, 0, 6, &b));
    try testing.expectEqualStrings("|fghij", rowStr(&s, 1, 6, &b));
}

test "the viewport counts visual rows" {
    var ta = TextAreaTyped(128).init();
    try wrapped(128, &ta, "aaaa bbbb cccc dddd eeee", 6, 2); // five rows
    var s = try Surface.init(testing.allocator, 6, 2);
    defer s.deinit(testing.allocator);
    _ = ta.control.keystroke(ctrl(.end));
    ta.control.render(&s);
    var b: [32]u8 = undefined;
    try testing.expectEqualStrings("dddd", rowStr(&s, 0, 6, &b));
    try testing.expectEqualStrings("eeee", rowStr(&s, 1, 6, &b));
    try testing.expect(ta.scrollLines(-1));
    ta.control.render(&s);
    try testing.expectEqualStrings("cccc", rowStr(&s, 0, 6, &b));
    try testing.expectEqualStrings("dddd", rowStr(&s, 1, 6, &b));
    try testing.expect(ta.scrollLines(-1));
    ta.control.render(&s);
    try testing.expectEqualStrings("bbbb", rowStr(&s, 0, 6, &b));
    try testing.expectEqualStrings("cccc", rowStr(&s, 1, 6, &b));
}

test "measure reports wrapped height" {
    var ta = TextAreaTyped(128).init();
    try ta.setText("aaaa bbbb cccc");
    try testing.expectEqual(@as(u16, 3), ta.control.measure(.{ .w = 6, .h = 20 }, core.layout.cell).h);
    try testing.expectEqual(@as(u16, 1), ta.control.measure(.{ .w = 40, .h = 20 }, core.layout.cell).h);
}

test "a width change keeps the first visible text" {
    var ta = TextAreaTyped(128).init();
    try wrapped(128, &ta, "aaaa bbbb cccc dddd eeee", 6, 2);
    var s = try Surface.init(testing.allocator, 20, 2);
    defer s.deinit(testing.allocator);
    ta.control.focused = false;
    _ = ta.control.keystroke(ctrl(.home));
    ta.control.render(&s);
    try testing.expect(ta.scrollLines(2)); // row 2 ("cccc", offset 10) on top
    ta.control.render(&s);
    try testing.expectEqual(@as(usize, 10), ta.view_off);
    ta.control.rect.w = 12; // "aaaa bbbb" / "cccc dddd" / "eeee"
    ta.control.render(&s);
    try testing.expect(ta.view_off <= 10);
    try testing.expectEqual(@as(usize, 10), ta.view_off); // "cccc dddd" starts at 10
    ta.control.rect.w = 20; // one row: the top row starts at or before the same byte
    ta.control.render(&s);
    try testing.expect(ta.view_off <= 10);
}

test "appendLine of a line wider than the field stays pinned to the tail" {
    var ta = TextAreaTyped(128).init();
    ta.follow_tail = true;
    ta.control.last_ctx = core.layout.cell;
    ta.control.rect = .{ .x = 0, .y = 0, .w = 6, .h = 3 };
    var s = try Surface.init(testing.allocator, 6, 3);
    defer s.deinit(testing.allocator);
    ta.appendLine("one");
    ta.appendLine("two");
    ta.appendLine("aaaa bbbb");
    ta.control.render(&s);
    var b: [32]u8 = undefined;
    try testing.expectEqualStrings("two", rowStr(&s, 0, 6, &b));
    try testing.expectEqualStrings("aaaa", rowStr(&s, 1, 6, &b));
    try testing.expectEqualStrings("bbbb", rowStr(&s, 2, 6, &b));
}

test "before any layout nothing wraps" {
    var ta = TextAreaTyped(128).init();
    try ta.setText("aaaa bbbb cccc");
    ta.control.rect = .{ .x = 0, .y = 0, .w = 6, .h = 4 }; // a rect, but never measured: no layout context
    try testing.expect(ta.control.last_ctx == null);
    try testing.expectEqual(@as(u16, 0), ta.wrapW());
    ta.ed.caret = 3;
    try testing.expect(!ta.control.keystroke(key(.arrow_down)));
    try testing.expect(!ta.control.keystroke(key(.arrow_up)));
}

test "appendLine of text that points into its own buffer survives the eviction" {
    var ta = TextAreaTyped(16).init();
    try ta.setText("aaaa\nbbbb\ncccc");
    ta.appendLine(ta.lastLine()); // full: "aaaa\n" is evicted from under the argument
    try testing.expectEqualStrings("bbbb\ncccc\ncccc", ta.slice());
    try ta.setText("aaaa\nbbbb\ncccc");
    ta.appendLine(ta.slice()); // the whole text, every byte of it evicted first
    try testing.expectEqualStrings("aaaa\nbbbb\ncccc", ta.slice());
}

// ── review batch 9 (b9 S1-S4, E1, E2) ───────────────────────────────────────────────────────────

test "trailing spaces are text the caret can sit after (b9 S1)" {
    const restore = core.glyphs.force(.ascii7);
    defer restore.restore();
    var ta = TextAreaTyped(64).init();
    try wrapped(64, &ta, "", 10, 2);
    typeStr(&ta, "abc ");
    ta.control.focused = true;
    var s = try Surface.init(testing.allocator, 10, 2);
    defer s.deinit(testing.allocator);
    ta.control.render(&s);
    var b: [32]u8 = undefined;
    try testing.expectEqualStrings("abc |", rowStr(&s, 0, 10, &b));
    try testing.expectEqual(@as(u16, 4), ta.control.vtable.text_caret.?(&ta.control).x);
    // the pixel face's caret rect is after the space too
    const pm = core.PixelMetrics{};
    const ctx = pixel_surface.layoutContextNative(pixel_surface.font8x8_metrics, &pm);
    ta.control.last_ctx = ctx;
    ta.control.rect = .{ .x = 0, .y = 0, .w = 200, .h = 50 };
    try testing.expectEqual(ctx.fieldInset() + ctx.textWidth("abc "), ta.control.vtable.text_caret.?(&ta.control).x);
    // indentation on an otherwise empty line
    ta.control.last_ctx = core.layout.cell;
    ta.control.rect = .{ .x = 0, .y = 0, .w = 10, .h = 2 };
    try ta.setText("   ");
    var s2 = try Surface.init(testing.allocator, 10, 2);
    defer s2.deinit(testing.allocator);
    ta.control.render(&s2);
    try testing.expectEqualStrings("   |", rowStr(&s2, 0, 10, &b));
    // End goes past trailing spaces
    try ta.setText("abc   ");
    ta.ed.caret = 1;
    _ = ta.control.keystroke(key(.end));
    try testing.expectEqual(@as(usize, 6), ta.ed.caret);
}

test "Down and Up across hard-broken rows at a full-width goal skip nothing and stick nowhere (b9 S2)" {
    var ta = TextAreaTyped(64).init();
    try wrapped(64, &ta, "xxxxx\naaaaaaaaaa", 6, 6); // wrap width 5: rows [0,5) [6,11) [11,16)
    ta.ed.caret = 5; // goal 5
    try testing.expect(ta.control.keystroke(key(.arrow_down)));
    try testing.expectEqual(@as(usize, 11), ta.ed.caret);
    try testing.expectEqual(@as(usize, 6), ta.caretRow().start); // drawn on row 1, not row 2
    try testing.expect(ta.control.keystroke(key(.arrow_up)));
    try testing.expectEqual(@as(usize, 5), ta.ed.caret);
    try testing.expect(ta.control.keystroke(key(.arrow_down)));
    try testing.expect(ta.control.keystroke(key(.arrow_down)));
    try testing.expectEqual(@as(usize, 16), ta.ed.caret);
}

test "appendLine stages only what the eviction would destroy (b9 S3)" {
    var ta = TextAreaTyped(16).init();
    try ta.setText("aaaa\nbbbb\ncccc");
    ta.appendLine(ta.slice()[3..]); // starts inside the evicted bytes, ends past them
    try testing.expectEqualStrings("cccc\na\nbbbb\ncccc", ta.slice());
    try ta.setText("aaaa\nbbbb\ncccc");
    ta.appendLine(ta.lastLine()); // survives the eviction: needs no staging
    try testing.expectEqualStrings("bbbb\ncccc\ncccc", ta.slice());
}

test "a large capacity: appendLine of its own tail works (b9 S3)" {
    const Big = TextAreaTyped(200 * 1024);
    var ta: *Big = try testing.allocator.create(Big);
    defer testing.allocator.destroy(ta);
    ta.initInPlace();
    const line: [1000]u8 = @splat('x');
    for (0..210) |_| ta.appendLine(&line);
    try testing.expect(ta.slice().len <= 200 * 1024);
    ta.appendLine(ta.lastLine());
    const t = ta.slice();
    try testing.expectEqual(@as(u8, '\n'), t[t.len - 1001]);
    try testing.expectEqual(@as(u8, '\n'), t[t.len - 2002]);
}

/// What `appendLine(line)` leaves in a `cap`-byte log holding `text`, by the plain rule: evict whole oldest lines
/// until the line fits, then `\n` (unless nothing is left) and the line.
fn appendModel(out: []u8, cap: usize, text: []const u8, line: []const u8) []const u8 {
    var k: usize = 0;
    while (text.len - k > 0 and text.len - k + 1 + line.len > cap) {
        const e = edit.lineEnd(text, k);
        k = if (e < text.len) e + 1 else text.len;
    }
    var n: usize = 0;
    @memcpy(out[n..][0 .. text.len - k], text[k..]);
    n += text.len - k;
    if (n > 0) {
        out[n] = '\n';
        n += 1;
    }
    @memcpy(out[n..][0..line.len], line);
    return out[0 .. n + line.len];
}

test "appendLine of any slice of its own text matches the plain rule (01M98VCD2)" {
    const texts = [_][]const u8{ "aaaa\nbbbb\ncccc", "aaaaaaaaaaaaaaa", "ab\ncd\nef\ngh\nij", "a\nb\nc\nd\ne\nf\ng\nh", "abcdefghijklmnop", "xy\n\n\nzz" };
    for (texts) |text| {
        for (0..text.len) |p| {
            for (1..text.len - p + 1) |n| {
                var ta = TextAreaTyped(16).init();
                try ta.setText(text);
                var want_buf: [64]u8 = undefined;
                const want = appendModel(&want_buf, 16, text, text[p..][0..n]);
                var keep: [64]u8 = undefined;
                @memcpy(keep[0..want.len], want);
                ta.appendLine(ta.slice()[p..][0..n]);
                testing.expectEqualStrings(keep[0..want.len], ta.slice()) catch |e| {
                    std.debug.print("text \"{s}\" p={d} n={d}\n", .{ text, p, n });
                    return e;
                };
            }
        }
    }
}

test "a capacity too large for the stack: appendLine of its own head works (01M98VCD2)" {
    const cap = 1024 * 1024; // a staging buffer of `cap` bytes would overflow the 128 KiB stack it runs on below
    const Big = TextAreaTyped(cap);
    var ta: *Big = try testing.allocator.create(Big);
    defer testing.allocator.destroy(ta);
    ta.initInPlace();
    var line: [1000]u8 = @splat('x');
    for (0..cap / 1001) |i| {
        line[0] = 'a' + @as(u8, @intCast(i % 26));
        ta.appendLine(&line);
    }
    const before = try testing.allocator.dupe(u8, ta.slice());
    defer testing.allocator.free(before);
    const Run = struct {
        fn run(t: *Big) void {
            t.appendLine(t.slice()[500..1500]); // starts in the evicted oldest line, ends in a surviving one
        }
    };
    const th = try std.Thread.spawn(.{ .stack_size = 128 * 1024 }, Run.run, .{ta});
    th.join();
    const t = ta.slice();
    var k: usize = 0; // the bytes evicted: whole oldest lines, until the 1000-byte line fits
    while (before.len - k + 1 + 1000 > cap) k += 1001;
    try testing.expect(k > 500); // the line's head (bytes 500..) was inside them, its tail survives
    try testing.expectEqual(before.len - k + 1 + 1000, t.len);
    try testing.expectEqualSlices(u8, before[k..], t[0 .. before.len - k]); // the survivors, slid down
    try testing.expectEqual(@as(u8, '\n'), t[before.len - k]);
    try testing.expectEqualSlices(u8, before[500..1500], t[t.len - 1000 ..]); // the line, intact
}

test "a carriage return counts the same rows in measure and in the drawn rows (b9 S4)" {
    var ta = TextAreaTyped(64).init();
    try wrapped(64, &ta, "abc\r\ndef", 20, 10);
    const d = ta.control.measure(.{ .w = 20, .h = 10 }, core.layout.cell);
    var n: usize = 1;
    var row = ta.rowAt(0);
    while (row.next) |nx| : (row = ta.rowAt(nx)) n += 1;
    try testing.expectEqual(n, d.h);
}

test "End on the last visible row does not scroll (b9 E1)" {
    var ta = TextAreaTyped(64).init();
    try wrapped(64, &ta, "aaaaaaaaaaaaaaaaaaaaaaaaa", 6, 4); // five rows of 5, a 4-row view
    var s = try Surface.init(testing.allocator, 6, 4);
    defer s.deinit(testing.allocator);
    ta.ed.caret = 17; // on row 3
    ta.control.render(&s);
    try testing.expectEqual(@as(usize, 0), ta.view_off);
    _ = ta.control.keystroke(key(.end)); // 20: the end of row 3, drawn there
    ta.control.render(&s);
    try testing.expectEqual(@as(usize, 0), ta.view_off);
}

test "an end-of-row affinity does not survive a width change (b9 E2)" {
    var ta = TextAreaTyped(64).init();
    try wrapped(64, &ta, "aaaaaaaaaa", 6, 4);
    ta.ed.caret = 2;
    _ = ta.control.keystroke(key(.end));
    try testing.expectEqual(@as(?usize, 5), ta.affinity());
    ta.control.rect.w = 8;
    try testing.expectEqual(@as(?usize, null), ta.affinity());
}

// ── IME composition (01M972P6X) ─────────────────────────────────────────────────────────────────

fn caretAt(ta: anytype, off: usize) void {
    _ = edit.moveTo(&ta.ed, off, false);
    ta.control.focused = true;
}

/// Underline flags of row `y`, one char per column: `_` underlined, `.` not.
fn ulRow(s: *const Surface, y: u16, w: u16, buf: []u8) []const u8 {
    for (0..w) |x| buf[x] = if (s.at(@intCast(x), y).underline) '_' else '.';
    return buf[0..w];
}

test "a preedit wraps with its line and the rows after it shift" {
    var ta = TextAreaTyped(128).init();
    try wrapped(128, &ta, "aaaa bbbb", 6, 4);
    caretAt(&ta, 4);
    try testing.expect(ta.control.setPreedit(" xxxx", null));
    var s = try Surface.init(testing.allocator, 6, 4);
    defer s.deinit(testing.allocator);
    ta.control.render(&s);
    var b: [32]u8 = undefined;
    try testing.expectEqualStrings("aaaa", rowStr(&s, 0, 6, &b));
    try testing.expectEqualStrings("xxxx|", rowStr(&s, 1, 6, &b));
    try testing.expectEqualStrings("bbbb", rowStr(&s, 2, 6, &b));
    var u: [8]u8 = undefined;
    try testing.expectEqualStrings("......", ulRow(&s, 0, 6, &u));
    try testing.expectEqualStrings("____..", ulRow(&s, 1, 6, &u));
    try testing.expectEqualStrings("......", ulRow(&s, 2, 6, &u));
    try testing.expectEqualStrings("aaaa bbbb", ta.slice());
    // The caret rect follows the cursor: row 1, after "xxxx".
    const cr = ta.control.vtable.text_caret.?(&ta.control);
    try testing.expectEqual(@as(u16, 1), cr.y);
    try testing.expectEqual(@as(u16, 4), cr.x);
}

test "a preedit wider than the row is drawn on each row it spans" {
    var ta = TextAreaTyped(128).init();
    try wrapped(128, &ta, "aaaa bbbb", 6, 4);
    caretAt(&ta, 4);
    _ = ta.control.setPreedit("xxxx", .{ .start = 4, .end = 4 });
    var s = try Surface.init(testing.allocator, 6, 4);
    defer s.deinit(testing.allocator);
    ta.control.render(&s);
    var b: [32]u8 = undefined;
    try testing.expectEqualStrings("aaaax", rowStr(&s, 0, 6, &b));
    try testing.expectEqualStrings("xxx|", rowStr(&s, 1, 6, &b));
    try testing.expectEqualStrings("bbbb", rowStr(&s, 2, 6, &b));
    var u: [8]u8 = undefined;
    try testing.expectEqualStrings("...._.", ulRow(&s, 0, 6, &u));
    try testing.expectEqualStrings("___...", ulRow(&s, 1, 6, &u));
    try testing.expectEqualStrings("......", ulRow(&s, 2, 6, &u));
    try testing.expectEqualStrings("aaaa bbbb", ta.slice());
}

test "a preedit over a selection deletes the selection first; a key clears it" {
    var ta = TextAreaTyped(128).init();
    try wrapped(128, &ta, "ab", 8, 2);
    caretAt(&ta, 1);
    _ = edit.moveTo(&ta.ed, 2, true);
    _ = ta.control.setPreedit("x", null);
    try testing.expectEqualStrings("a", ta.slice());
    try testing.expect(ta.preedit.active());
    _ = ta.control.keystroke(key(.arrow_left));
    try testing.expect(!ta.preedit.active());
}

test "read_only ignores a preedit" {
    var ta = TextAreaTyped(128).init();
    try wrapped(128, &ta, "ab", 8, 2);
    ta.read_only = true;
    caretAt(&ta, 1);
    try testing.expect(ta.control.setPreedit("x", null));
    try testing.expect(!ta.preedit.active());
}

test "the caret after trailing spaces stays inside the field" {
    var ta = TextAreaTyped(128).init();
    try wrapped(128, &ta, "abcde ", 6, 2); // wrap width 5: the space does not fit beside the caret glyph
    caretAt(&ta, 6);
    var s = try Surface.init(testing.allocator, 6, 2);
    defer s.deinit(testing.allocator);
    ta.control.render(&s);
    var b: [32]u8 = undefined;
    try testing.expectEqualStrings("abcde|", rowStr(&s, 0, 6, &b));
    const cr = ta.control.vtable.text_caret.?(&ta.control);
    try testing.expect(cr.x + cr.w <= 6);
}

test "semanticRows is the screen rows the render draws, and the semanticCaret view is one of them" {
    var ta = TextAreaTyped(128).init();
    try wrapped(128, &ta, "aaaa bbbb cccc\nxx\n", 6, 2);
    caretAt(&ta, 0);
    var s = try Surface.init(testing.allocator, 6, 2);
    defer s.deinit(testing.allocator);
    ta.control.render(&s); // two rows shown: the viewport height is known
    var b: [32]u8 = undefined;
    // the rows the cell face draws: the same breaks, row by row (its own wrap code)
    try testing.expectEqualStrings("|aaaa", rowStr(&s, 0, 6, &b)); // the caret is drawn in the first row
    try testing.expectEqualStrings("bbbb", rowStr(&s, 1, 6, &b));
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const rows = try ta.control.vtable.semanticRows.?(&ta.control, arena.allocator());
    try testing.expectEqualSlices(u32, &.{ 0, 5, 10, 15, 18 }, rows); // the last: the empty row after the final break
    // a narrower field breaks sooner, and the rows follow it
    ta.control.rect.w = 4;
    const narrow = try ta.control.vtable.semanticRows.?(&ta.control, arena.allocator());
    try testing.expect(narrow.len > rows.len);
    try testing.expectEqual(@as(u32, 0), narrow[0]);
    for (narrow[1..], 0..) |r, i| try testing.expect(r > narrow[i]);
    // the view is always a row start
    const sc = ta.control.vtable.semanticCaret.?(&ta.control);
    for (narrow) |r| if (r == sc.view) break else {} else return error.ViewNotARowStart;
    // no layout yet: nothing wraps, one row per hard line
    var fresh = TextAreaTyped(128).init();
    try fresh.setText("aaaa bbbb cccc\nxx");
    const hard = try fresh.control.vtable.semanticRows.?(&fresh.control, arena.allocator());
    try testing.expectEqualSlices(u32, &.{ 0, 15 }, hard);
    var empty = TextAreaTyped(128).init();
    try testing.expectEqualSlices(u32, &.{0}, try empty.control.vtable.semanticRows.?(&empty.control, arena.allocator()));
}

test "semanticScroll puts the row holding an offset at the top or the bottom of the viewport, as far as the text allows" {
    var ta = TextAreaTyped(128).init();
    try wrapped(128, &ta, "aaaa bbbb cccc\nxx\nyy", 6, 2);
    var s = try Surface.init(testing.allocator, 6, 2);
    defer s.deinit(testing.allocator);
    ta.control.render(&s);
    const f = ta.control.vtable.semanticScroll.?;
    // rows: 0 "aaaa", 5 "bbbb", 10 "cccc", 15 "xx", 18 "yy"
    f(&ta.control, 5, true);
    try testing.expectEqual(@as(usize, 5), ta.control.vtable.semanticCaret.?(&ta.control).view);
    f(&ta.control, 12, true);
    try testing.expectEqual(@as(usize, 10), ta.control.vtable.semanticCaret.?(&ta.control).view);
    f(&ta.control, 12, false); // at the bottom: the row above is the top
    try testing.expectEqual(@as(usize, 5), ta.control.vtable.semanticCaret.?(&ta.control).view);
    f(&ta.control, 19, true); // the last row cannot be the top of a full screen: the last screen
    try testing.expectEqual(@as(usize, 15), ta.control.vtable.semanticCaret.?(&ta.control).view);
    f(&ta.control, 0, true);
    try testing.expectEqual(@as(usize, 0), ta.control.vtable.semanticCaret.?(&ta.control).view);
    // before the first render the viewport height is unknown: nothing moves
    var cold = TextAreaTyped(128).init();
    try wrapped(128, &cold, "aaaa bbbb cccc", 6, 2);
    const was = cold.control.vtable.semanticCaret.?(&cold.control).view;
    cold.control.vtable.semanticScroll.?(&cold.control, 0, true);
    try testing.expectEqual(was, cold.control.vtable.semanticCaret.?(&cold.control).view);
}

test "semanticRows: a CRLF break gives no row start between the CR and the LF" {
    var ta = TextAreaTyped(128).init();
    try wrapped(128, &ta, "abc\r\ndef", 20, 3);
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const rows = try ta.control.vtable.semanticRows.?(&ta.control, arena.allocator());
    try testing.expectEqualSlices(u32, &.{ 0, 5 }, rows);
    // and every answer of the hook is one the node table accepts
    try testing.expect(prism_node_table.validRows(rows, ta.slice()));
}

test "semanticRows: with a composition active the rows are folded back to buffer offsets and still ascend" {
    var ta = TextAreaTyped(128).init();
    try wrapped(128, &ta, "aaaa bbbb", 6, 4);
    caretAt(&ta, 4);
    try testing.expect(ta.control.setPreedit(" xxxx", null));
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const rows = try ta.control.vtable.semanticRows.?(&ta.control, arena.allocator());
    // display rows "aaaa" / " xxxx" / "bbbb": the composition's own row starts at the caret, the next row where "bbbb" is in the buffer
    try testing.expectEqualSlices(u32, &.{ 0, 4, 5 }, rows);
    try testing.expect(prism_node_table.validRows(rows, ta.slice()));
    // a composition that fills a row alone adds no row of its own
    try testing.expect(ta.control.setPreedit("xxxxxxxxxxxx", null));
    const wide = try ta.control.vtable.semanticRows.?(&ta.control, arena.allocator());
    try testing.expect(prism_node_table.validRows(wide, ta.slice()));
    for (wide[1..], 0..) |r, i| try testing.expect(r > wide[i]);
}

const prism_node_table = @import("../semantic/node_table.zig"); // tests only: what the node table accepts of the hook's rows
