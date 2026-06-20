//! `A11yReader` — an accessibility reading-order sink for the semantic projection. Walks the
//! cap-gated tree in projection order and produces a flat transcript string — the sequence of
//! utterances a screen reader would speak when traversing the visible UI. Each observable node
//! becomes one line of the form:
//!
//!   `<role> "<name>" [<state-tokens>] [<verbs>]`
//!
//! State tokens: `checked`, `focused`, `selected`, `disabled` — only those that are true.
//! Verb tokens: `{invoke}`, `{toggle}`, `{set_value}`, … — only those the viewer's caps allow.
//! Groups are entered (their children follow) and then closed. Sealed (tombstoned) nodes emit
//! `<sealed: role>` (existence-disclosed but inaccessible). Silenced (non-tombstoned redacted)
//! nodes emit nothing — the same silence the semantic projection guarantees.
//!
//! **Value controls**: Slider, ProgressBar, NumericUpDown, Stepper, Pagination, ComboBox all carry
//! their agent-readable value via `NativeWidget.value` / `NativeWidget.selected` / `NativeWidget.text`.
//! The A11yReader surfaces what the *semantic* projection exposes: `name` + `state.checked` for
//! toggles, `name` (which controls set to the selected item) for ComboBox/Breadcrumb, and verbs
//! for value-adjustable controls (Slider's `set_value`, NumericUpDown's `set_value`, etc.). For
//! a richer "current value = N" utterance the caller should set the control's `name` to include
//! the current value (e.g. `sl.control.name = "Volume 72%"`) — that is the clean separation:
//! `name` is author-authored copy; this sink reads it verbatim.

const std = @import("std");
const core = @import("../core/core.zig");
const Role = core.Role;
const State = core.State;
const Action = core.Action;
const CapSet = core.CapSet;
const FixedBuf = core.FixedBuf;

/// An a11y reading-order sink. Produces a flat transcript in a fixed 8 KiB buffer.
/// Feed it to `semanticView` to transcribe the projected tree.
pub const A11yReader = struct {
    buf: FixedBuf(8192) = .{},

    /// Called by `semanticView` when entering an observable node.
    pub fn open(self: *A11yReader, role: Role, name: []const u8, state: State, actions: []const Action, caps: CapSet) void {
        // Role name
        self.buf.put(@tagName(role));
        // Name (if set)
        if (name.len > 0) {
            self.buf.put(" \"");
            self.buf.put(name);
            self.buf.put("\"");
        }
        // State tokens (only truthy flags)
        if (state.checked) self.buf.put(" checked");
        if (state.focused) self.buf.put(" focused");
        if (state.selected) self.buf.put(" selected");
        if (state.disabled) self.buf.put(" disabled");
        // Verb tokens (cap-attenuated — only verbs the viewer's caps satisfy)
        for (actions) |a| {
            if (!caps.has(a.cap)) continue;
            self.buf.put(" {");
            self.buf.put(@tagName(a.verb));
            self.buf.put("}");
        }
        self.buf.put("\n");
    }

    /// Called by `semanticView` for a tombstoned (existence-disclosed) unobservable node.
    pub fn tomb(self: *A11yReader, role: Role) void {
        self.buf.put("<sealed: ");
        self.buf.put(@tagName(role));
        self.buf.put(">\n");
    }

    /// Called by `semanticView` when leaving an observable node. No output for the close — the
    /// reading-order transcript is flat (children already emitted between open + close).
    pub fn close(_: *A11yReader, _: Role) void {}

    /// The full transcript as a string slice (valid for the receiver's lifetime).
    pub fn slice(self: *const A11yReader) []const u8 {
        return self.buf.slice();
    }

    /// Reset the transcript so the reader can be reused for a fresh projection.
    pub fn reset(self: *A11yReader) void {
        self.buf.len = 0;
    }
};

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;
const semanticView = @import("projection.zig").semanticView;
const controls = @import("../controls/controls.zig");
const TextBlock = controls.TextBlock;
const StackPanel = controls.StackPanel;
const Checkbox = controls.Checkbox;
const RadioButton = controls.RadioButton;
const Slider = controls.Slider;
const ProgressBar = controls.ProgressBar;
const ComboBox = controls.ComboBox;
const Accordion = controls.Accordion;
const AccordionSection = controls.AccordionSection;
const Stepper = controls.Stepper;
const Breadcrumb = controls.Breadcrumb;
const BreadcrumbSegment = controls.BreadcrumbSegment;
const Pagination = controls.Pagination;
const NumericUpDown = controls.NumericUpDown;
const Signal = @import("../reactivity/reactivity.zig").Signal;
const Cap = core.Cap;
const Control = core.Control;

test "A11yReader: basic transcript — role name state verbs in reading order" {
    var btn = TextBlock.init("Go");
    btn.control.role = .button;
    btn.control.name = "Go";
    btn.control.actions = &.{.{ .verb = .invoke }};

    var lbl = TextBlock.init("Status");
    lbl.control.role = .label;
    lbl.control.name = "Status";

    var root = StackPanel.init(&.{ &btn.control, &lbl.control });
    var rd = A11yReader{};
    semanticView(&root.control, .{}, &rd);
    const t = rd.slice();
    try testing.expect(std.mem.indexOf(u8, t, "button \"Go\" {invoke}\n") != null);
    try testing.expect(std.mem.indexOf(u8, t, "label \"Status\"\n") != null);
    // The group appears first (root panel — role=group, no name)
    try testing.expect(std.mem.indexOf(u8, t, "group\n") != null);
}

test "A11yReader: Checkbox — checked state appears in transcript" {
    var cb = Checkbox.init("Dark mode", true); // starts checked
    var rd = A11yReader{};
    semanticView(&cb.control, .{}, &rd);
    const t = rd.slice();
    try testing.expect(std.mem.indexOf(u8, t, "toggle \"Dark mode\" checked {toggle}\n") != null);
}

test "A11yReader: Checkbox unchecked — no 'checked' token" {
    var cb = Checkbox.init("Dark mode", false);
    var rd = A11yReader{};
    semanticView(&cb.control, .{}, &rd);
    const t = rd.slice();
    try testing.expect(std.mem.indexOf(u8, t, "toggle \"Dark mode\" {toggle}\n") != null);
    try testing.expect(std.mem.indexOf(u8, t, "checked") == null);
}

test "A11yReader: RadioButton — checked state in transcript" {
    var group = Signal(usize).init(0);
    var ra = RadioButton.init("Option A", 0, &group);
    var rb = RadioButton.init("Option B", 1, &group);
    var root = StackPanel.init(&.{ &ra.control, &rb.control });
    // Render to sync sem_state.checked (RadioButton syncs in renderFn; measure/arrange also fine here)
    var rd = A11yReader{};
    // Force sem_state on ra (group=0, ra.index=0 → selected)
    ra.control.sem_state.checked = ra.isChecked();
    rb.control.sem_state.checked = rb.isChecked();
    semanticView(&root.control, .{}, &rd);
    const t = rd.slice();
    try testing.expect(std.mem.indexOf(u8, t, "toggle \"Option A\" checked {toggle}\n") != null);
    try testing.expect(std.mem.indexOf(u8, t, "toggle \"Option B\" {toggle}\n") != null);
}

test "A11yReader: Slider — field role + set_value absent (Slider uses Verb.set_value only via key, not actions)" {
    // Slider has role=.field but no actions[] — it drives value through the keyboard only.
    // The transcript should show `field "Volume"` with no verb tokens.
    var sl = Slider.initNamed("Volume", 0, 100, 1, 50);
    var rd = A11yReader{};
    semanticView(&sl.control, .{}, &rd);
    const t = rd.slice();
    try testing.expect(std.mem.indexOf(u8, t, "field \"Volume\"\n") != null);
}

test "A11yReader: ProgressBar — region role + name in transcript" {
    var pb = ProgressBar.init("Loading");
    pb.setValue(0.4);
    var rd = A11yReader{};
    semanticView(&pb.control, .{}, &rd);
    const t = rd.slice();
    try testing.expect(std.mem.indexOf(u8, t, "region \"Loading\"\n") != null);
}

test "A11yReader: ComboBox — list role + name in transcript" {
    const items = [_][]const u8{ "Red", "Green", "Blue" };
    var cb = ComboBox.initNamed("Color", &items);
    var rd = A11yReader{};
    semanticView(&cb.control, .{}, &rd);
    const t = rd.slice();
    try testing.expect(std.mem.indexOf(u8, t, "list \"Color\"\n") != null);
}

test "A11yReader: Accordion sections — region role + section title + checked when expanded" {
    var c1 = TextBlock.init("body A");
    var c2 = TextBlock.init("body B");
    var secs = [_]AccordionSection{
        .{ .title = "Section A", .content = &c1.control },
        .{ .title = "Section B", .content = &c2.control, .expanded = false },
    };
    var acc = Accordion.init(&secs, false);
    // Expand section A
    acc.toggle(0);
    // Measure + arrange to sync sem_state (arrange is where the sync fires)
    _ = acc.control.measure(.{ .w = 40, .h = 20 }, core.layout.cell);
    acc.control.arrange(.{ .x = 0, .y = 0, .w = 40, .h = 20 });

    var rd = A11yReader{};
    semanticView(&acc.control, .{}, &rd);
    const t = rd.slice();
    // Section A is expanded → checked in transcript
    try testing.expect(std.mem.indexOf(u8, t, "region \"Section A\" checked {toggle}\n") != null);
    // Section B is collapsed → no checked token
    try testing.expect(std.mem.indexOf(u8, t, "region \"Section B\" {toggle}\n") != null);
}

test "A11yReader: Stepper — group role + set_value action in transcript" {
    var st = Stepper.init(5, 2);
    var rd = A11yReader{};
    semanticView(&st.control, .{}, &rd);
    const t = rd.slice();
    try testing.expect(std.mem.indexOf(u8, t, "group {set_value}\n") != null);
}

test "A11yReader: Pagination — group role + set_value action in transcript" {
    var pg = Pagination.init(10, 3);
    var rd = A11yReader{};
    semanticView(&pg.control, .{}, &rd);
    const t = rd.slice();
    try testing.expect(std.mem.indexOf(u8, t, "group {set_value}\n") != null);
}

test "A11yReader: Breadcrumb — group role + name = active segment in transcript" {
    var bc = Breadcrumb.init(&.{
        .{ .label = "Home" },
        .{ .label = "Settings" },
        .{ .label = "Account" },
    });
    var rd = A11yReader{};
    semanticView(&bc.control, .{}, &rd);
    const t = rd.slice();
    try testing.expect(std.mem.indexOf(u8, t, "group \"Account\"\n") != null);
}

test "A11yReader: NumericUpDown — field role + set_value action in transcript" {
    var nud = NumericUpDown.initNamed("Temperature", 0, 100, 1, 22);
    var rd = A11yReader{};
    semanticView(&nud.control, .{}, &rd);
    const t = rd.slice();
    try testing.expect(std.mem.indexOf(u8, t, "field \"Temperature\" {set_value}\n") != null);
}

test "A11yReader: sealed (tombstoned) node appears as <sealed: role>" {
    const SECRET: Cap = 5;
    var pw = TextBlock.init("x");
    pw.control.role = .field;
    pw.control.name = "password";
    pw.control.observe_cap = SECRET;
    pw.control.tombstone = true;

    var rd = A11yReader{};
    semanticView(&pw.control, .{}, &rd);
    const t = rd.slice();
    try testing.expect(std.mem.indexOf(u8, t, "<sealed: field>\n") != null);
    try testing.expect(std.mem.indexOf(u8, t, "password") == null);
}

test "A11yReader: silenced (non-tombstoned redacted) node emits nothing" {
    const SECRET: Cap = 6;
    var inner = TextBlock.init("secret");
    inner.control.role = .label;
    inner.control.name = "secret-label";
    inner.control.observe_cap = SECRET;
    // NOT tombstoned: complete silence

    var shown = TextBlock.init("x");
    shown.control.role = .label;
    shown.control.name = "visible";

    var root = StackPanel.init(&.{ &shown.control, &inner.control });
    var rd = A11yReader{};
    semanticView(&root.control, .{}, &rd);
    const t = rd.slice();
    try testing.expect(std.mem.indexOf(u8, t, "visible") != null);
    try testing.expect(std.mem.indexOf(u8, t, "secret") == null);
}

test "A11yReader: reset clears the transcript for reuse" {
    var btn = TextBlock.init("X");
    btn.control.role = .button;
    btn.control.name = "X";
    var rd = A11yReader{};
    semanticView(&btn.control, .{}, &rd);
    try testing.expect(rd.slice().len > 0);
    rd.reset();
    try testing.expectEqual(@as(usize, 0), rd.slice().len);
}
