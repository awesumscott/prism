//! What caps a control PRESENTS when the user activates it — the native projection's platform-free
//! half of the activation path.
//!
//! Same split, and the same reason, as `win32_overlay.zig`'s: a DECISION half that is pure `*Control`
//! reasoning and a CALL half that is USER32. §3a's force is the one that matters here — "Native has no
//! host-testable gate beyond the cross-build, so logic that can live in model code should" — and this
//! module exists because that gap let a real bug live in `onCommand` unnoticed until someone ran the
//! backend on an actual Windows desktop.
//!
//! THE BUG THIS MODULE IS THE FIX FOR (01M2EZYZ1S, found on real Windows 2026-09-14). `win32.zig`'s
//! `onCommand` — the WM_COMMAND route a mouse click takes — invoked every control's verb with a bare
//! empty `CapSet`:
//!
//!     .button => prism.invokeAction(e.control, .invoke, .{}) catch {},
//!     .checkbox, .radio => prism.invokeAction(e.control, .toggle, .{}) catch {},
//!
//! while every KEYBOARD path presents the control's own `invoke_caps` (`Button.onKeyFn`,
//! `Checkbox.onKeyFn`, `RadioButton.onKeyFn`). So a host that set `invoke_caps` to hold a cap got its
//! cap-gated action on Enter/Space and SILENCE on a click — the mouse strictly weaker than the
//! keyboard, with no error anywhere because `invokeAction`'s `Denied` is swallowed by design. The
//! function's own doc comment already claimed the parity it was breaking ("the same cap-checked path an
//! agent or the keyboard uses").
//!
//! Two properties keep it fixed rather than merely fixed-once. First, the answer lives HERE, in one
//! function both the test and `onCommand` call, so there is no second copy to drift. Second, the kind
//! is DERIVED from the control's own widget descriptor rather than passed in: a caller cannot present
//! the wrong control's caps by handing over a mismatched kind, which is the failure mode a
//! `(kind, control)` pair invites. The cast-back is each control's vtable-guarded `fromControl`, never a
//! `@fieldParentPtr` keyed on a `WidgetKind` (any control, a host's included, can report `.button`).

const std = @import("std");
const prism = @import("prism");

const Control = prism.Control;
const CapSet = prism.CapSet;

/// The caps `c` presents when the USER activates it (a click, Enter, Space) — the control's own
/// `invoke_caps`, which is PUBLIC-only (`.{}`) by default.
///
/// Returns the empty set for any control that is not a Button, Checkbox or RadioButton, which is the correct
/// conservative answer: an action with a non-PUBLIC cap on such a control is simply not user-activatable,
/// exactly as it was before. Note the asymmetry that makes this safe — a control gaining an
/// `invoke_caps` field but not a line here is DENIED (a missing affordance), never wrongly permitted.
pub fn activationCaps(c: *Control) CapSet {
    // `fromControl` checks the control's own vtable, so a host control that merely REPORTS `.button` through its widget descriptor
    // is not cast into a `Button` (the `@fieldParentPtr` on a descriptor kind this replaced was UB for it).
    if (prism.Button.fromControl(c)) |b| return b.invoke_caps;
    if (prism.Checkbox.fromControl(c)) |cb| return cb.invoke_caps;
    if (prism.RadioButton.fromControl(c)) |r| return r.invoke_caps;
    if (prism.Tag.fromControl(c)) |t| return t.invoke_caps; // the chip's close: its keyboard path presents the same set
    return .{};
}

// ── tests ─────────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;

const ADMIN: prism.Cap = @fromBackingInt(@intCast(1));
const OTHER: prism.Cap = @fromBackingInt(@intCast(2));

test "activationCaps: each control presents its OWN invoke_caps, not an empty set" {
    // The POSITIVE half. This is the assertion the bug would have failed: before the fix `onCommand`
    // hardcoded `.{}` here, so every one of these would have come back holding nothing.
    const held = [_]prism.Cap{ADMIN};

    var btn = prism.Button.init("Delete", &.{.{ .verb = .invoke, .cap = ADMIN }});
    btn.invoke_caps = .{ .held = &held };
    try testing.expect(activationCaps(&btn.control).has(ADMIN));

    var cb = prism.Checkbox.init("wrap", false);
    cb.invoke_caps = .{ .held = &held };
    try testing.expect(activationCaps(&cb.control).has(ADMIN));

    var group = prism.Signal(usize).init(0); // a radio's selection lives in its shared group Signal
    var rb = prism.RadioButton.init("one", 0, &group);
    rb.invoke_caps = .{ .held = &held };
    try testing.expect(activationCaps(&rb.control).has(ADMIN));
}

test "activationCaps: the DEFAULT is PUBLIC-only, and an unheld cap is genuinely not held" {
    // The NEGATIVE half. A function that returned a set holding EVERYTHING would pass the test above;
    // it must also refuse a cap the control does not hold, and default to holding none.
    var btn = prism.Button.init("Save", &.{});
    try testing.expect(!activationCaps(&btn.control).has(ADMIN));

    const held = [_]prism.Cap{ADMIN};
    btn.invoke_caps = .{ .held = &held };
    try testing.expect(activationCaps(&btn.control).has(ADMIN));
    try testing.expect(!activationCaps(&btn.control).has(OTHER)); // holds ADMIN, and ONLY admin
}

test "activationCaps: two controls of the SAME kind do not share an answer" {
    // The fixture trap Enix's debugging.md §Diagnostic integrity names explicitly: a test that reuses ONE
    // instance where the assertion needs them to DIFFER proves nothing about which control was read.
    // An implementation that ignored `c` and returned a single global would pass every assertion above.
    const held = [_]prism.Cap{ADMIN};
    var granted = prism.Button.init("Delete", &.{.{ .verb = .invoke, .cap = ADMIN }});
    granted.invoke_caps = .{ .held = &held };
    var denied = prism.Button.init("Delete", &.{.{ .verb = .invoke, .cap = ADMIN }});

    try testing.expect(activationCaps(&granted.control).has(ADMIN));
    try testing.expect(!activationCaps(&denied.control).has(ADMIN));
}

test "activationCaps: a control with no invoke_caps field yields the empty set, not a wrong one" {
    // A TextBlock has no `invoke_caps` and is not user-activatable. The `else` arm must be reachable and
    // must answer conservatively — if this ever returned something non-empty, an unrelated control would
    // start satisfying cap gates.
    var tb = prism.TextBlock.init("label");
    try testing.expect(!activationCaps(&tb.control).has(ADMIN));
    try testing.expect(!activationCaps(&tb.control).has(OTHER));
}

test "activationCaps: a bare Control that REPORTS .button gets empty caps, not a cast into a Button" {
    // A host control whose widget descriptor says `.button` but which is no `prism.Button`: the old `@fieldParentPtr` keyed on the
    // kind read `invoke_caps` out of whatever bytes lay around the Control. `fromControl` checks the vtable, so the answer is `.{}`.
    const Fake = struct {
        fn widget(_: *const Control) prism.NativeWidget {
            return .{ .payload = .button };
        }
        fn measure(_: *Control, _: prism.Size, _: prism.LayoutContext) prism.Size {
            return .{};
        }
        fn arrange(_: *Control, _: prism.Rect) void {}
        fn render(_: *const Control, _: *prism.Surface) void {}
        fn children(_: *Control) []const *Control {
            return &.{};
        }
        const vt = Control.VTable{ .measure = measure, .arrange = arrange, .render = render, .children = children, .native = .{ .widget = widget } };
    };
    var c = Control{ .vtable = &Fake.vt };
    try testing.expect(!activationCaps(&c).has(ADMIN));
    try testing.expect(!activationCaps(&c).has(OTHER));
}
