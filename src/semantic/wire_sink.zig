//! `SemanticWire` — a projection sink that emits the cap-gated semantic tree as TYPED, structured
//! events (NOT a flat text outline, unlike `text_sink.zig`'s `SemanticText`). This is the sink that
//! crosses a process boundary: an agent reads the PROJECTED events (which nodes/verbs it may see),
//! never the raw tree and never a cap id it could replay. The structural payoff that makes this safe
//! to put on a wire is inherited unchanged from `projection.semanticView`: an unobservable + un-
//! tombstoned subtree is NEVER walked, so its bytes NEVER enter this sink — redaction happens BEFORE
//! serialization, by construction (the omit-before-serialize property the host tests below pin).
//!
//! Wire shape (the "structured, not text" requirement): the sink buffers a sequence of fixed-layout
//! `Event`s. Each carries a typed tag (`open`/`tomb`/`close`), the node's `role`/`state` (packed
//! enums/bits, not their `@tagName`), a length-prefixed `name`, and the cap-ATTENUATED verb set (only
//! the verbs the viewer's caps satisfy — the same attenuation `SemanticText` does, but as enum values).
//! `serialize` packs the buffered events into a byte stream a transport pages; `Reader` walks that
//! stream back into typed events. The Enix side (`wire/display.zig` `WIN_SEM_READ`) pages this byte
//! stream one chunk per round-trip because a whole tree overflows the 56-byte IPC payload — exactly
//! the paging `WIN_LIST_REQ` already does for the 8-window list.

const std = @import("std");
const core = @import("../core/core.zig");
const Role = core.Role;
const State = core.State;
const Action = core.Action;
const CapSet = core.CapSet;
const Verb = core.Verb;
const FixedBuf = core.FixedBuf;

/// The typed event tag. A projection is a pre-order stream of these, mirroring the open/tomb/close
/// shape `semanticView` drives — but as a value an agent reads, not a rendered line.
pub const EventKind = enum(u8) { open = 1, tomb = 2, close = 3 };

/// One structured projection event. `name` is a SLICE into the sink's own name arena (valid for the
/// sink's lifetime); the byte serializer length-prefixes it. `verbs` are the cap-ATTENUATED verbs the
/// viewer may invoke — the viewer never sees a verb whose cap it doesn't hold (the projection IS the
/// boundary). `tomb`/`close` carry only `role`; `open` carries the full descriptor.
pub const Event = struct {
    kind: EventKind,
    role: Role = .group,
    state: State = .{},
    name: []const u8 = "",
    verbs: []const Verb = &.{},
};

/// Wire-encoded verb id: the `Verb` enum's integer tag, stable on the wire. Kept as a distinct u8 so
/// a serializer never leaks the prism in-process enum layout assumption to a reader on the other side.
pub fn verbId(v: Verb) u8 {
    return @intFromEnum(v);
}
pub fn verbFromId(id: u8) ?Verb {
    return checkedEnum(Verb, id);
}

/// Convert an int to enum `E` only if it names a defined tag, else null (Zig 0.16 dropped
/// `std.meta.intToEnum`). A reader validates every byte off the wire through this — a garbage tag
/// never `@enumFromInt`s into illegal-behavior territory.
fn checkedEnum(comptime E: type, v: u8) ?E {
    inline for (@typeInfo(E).@"enum".fields) |f| {
        if (f.value == v) return @enumFromInt(v);
    }
    return null;
}

/// Pack the `State` bitfields into a single wire byte (the packed struct is <8 bits; the wire carries a
/// full byte so the layout stays fixed even if a bit is added). `stateFromByte` is the inverse.
pub fn stateByte(s: State) u8 {
    const Backing = @typeInfo(State).@"struct".backing_integer.?;
    return @as(u8, @as(Backing, @bitCast(s)));
}
pub fn stateFromByte(b: u8) State {
    const Backing = @typeInfo(State).@"struct".backing_integer.?;
    return @bitCast(@as(Backing, @truncate(b)));
}

/// The structured-wire sink. Buffers typed events (the `open`/`tomb`/`close` calls the projection
/// drives) plus a name arena, all in fixed `.bss` (no allocator — every prism consumer is allocator-
/// free). `MAX_EVENTS`/`NAME_CAP`/`MAX_VERBS` bound a tree; an overflow clamps (drops the surplus tail)
/// rather than faulting, the `FixedBuf` discipline. `serialize` writes the buffered events into a byte
/// stream the wire pages; the bytes of a redacted subtree are never present because the projection
/// never `open`ed it.
pub const MAX_EVENTS = 64;
pub const NAME_CAP = 1024;
/// Max attenuated verbs a node may carry on the wire. This MUST be ≥ the `Verb` enum's cardinality: a node
/// can legitimately offer every verb (each gated by a cap the viewer happens to hold), and the wire is the
/// DISCOVERY surface — if it clamped below cardinality, a viewer could fail to SEE a verb the invoke path
/// (which honors all of them) still ENFORCES. The comptime assert below makes that under-report unrepresentable
/// (A4): grow this constant when a `Verb` is added, or the build fails here rather than silently truncating.
pub const MAX_VERBS = @typeInfo(Verb).@"enum".fields.len;
comptime {
    if (MAX_VERBS < @typeInfo(Verb).@"enum".fields.len)
        @compileError("MAX_VERBS must be >= the Verb enum cardinality so the wire can disclose every verb a node offers");
}

pub const SemanticWire = struct {
    events: [MAX_EVENTS]Event = undefined,
    n: usize = 0,
    names: FixedBuf(NAME_CAP) = .{},
    // Per-event verb storage (flat, indexed by event): a small fixed scratch so `Event.verbs` points
    // into stable backing for the sink's lifetime (the projection's `actions` slice is transient).
    verb_buf: [MAX_EVENTS][MAX_VERBS]Verb = undefined,
    overflowed: bool = false, // an event/name/verb didn't fit — the projection exceeded the bounds

    /// Project-sink: an observable node. Records a typed `open` event with the role/state/name and the
    /// cap-ATTENUATED verbs (only those `caps` satisfies). The name is copied into the arena so the
    /// event outlives the walk; a clamp on any bound sets `overflowed` (the reader can see truncation).
    pub fn open(self: *SemanticWire, role: Role, name: []const u8, state: State, actions: []const Action, caps: CapSet) void {
        if (self.n >= MAX_EVENTS) {
            self.overflowed = true;
            return;
        }
        // Copy the name into the arena (the projection's `name` slice is the live tree's, transient).
        const start = self.names.len;
        self.names.put(name);
        const stored = self.names.slice()[start..self.names.len];
        if (stored.len != name.len) self.overflowed = true; // the arena clamped

        // Attenuate verbs by cap — the SAME rule SemanticText applies, but as typed enum values: a
        // verb whose cap the viewer doesn't hold is NEVER emitted (so a hidden action can't be replayed).
        var vbuf = &self.verb_buf[self.n];
        var vn: usize = 0;
        for (actions) |a| {
            if (!caps.has(a.cap)) continue; // unheld ⇒ omit (attenuation = part of the projection)
            if (vn >= MAX_VERBS) {
                self.overflowed = true;
                break;
            }
            vbuf[vn] = a.verb;
            vn += 1;
        }
        self.events[self.n] = .{ .kind = .open, .role = role, .state = state, .name = stored, .verbs = vbuf[0..vn] };
        self.n += 1;
    }

    /// Project-sink: an unobservable-but-tombstoned node — a sealed marker (role only; NO name, the
    /// secret stays hidden). This is the ONLY thing a redacted node may emit, and only when it opted in
    /// to existence-disclosure via `tombstone`; a redacted+untombstoned node emits nothing (silence).
    pub fn tomb(self: *SemanticWire, role: Role) void {
        if (self.n >= MAX_EVENTS) {
            self.overflowed = true;
            return;
        }
        self.events[self.n] = .{ .kind = .tomb, .role = role };
        self.n += 1;
    }

    /// Project-sink: end of an opened node's children.
    pub fn close(self: *SemanticWire, role: Role) void {
        if (self.n >= MAX_EVENTS) {
            self.overflowed = true;
            return;
        }
        self.events[self.n] = .{ .kind = .close, .role = role };
        self.n += 1;
    }

    pub fn slice(self: *const SemanticWire) []const Event {
        return self.events[0..self.n];
    }

    /// Wire header flag bits (the stream's first byte). `truncated` surfaces a producer-side clamp (an
    /// event/name/verb didn't fit a `FixedBuf` bound) ACROSS the wire — without it, a clamp is silent to a
    /// reader paging the bytes, so it can't tell a short tree from a truncated one (the A4 surfacing gap).
    pub const FLAG_TRUNCATED: u8 = 1 << 0;

    /// Serialize the buffered events into `out` as a compact byte stream the transport pages. Layout:
    ///   [flags:u8] then, per event: [kind:u8][role:u8][state:u8][name_len:u8][name…][verb_count:u8][verb:u8…]
    /// (tomb/close carry name_len=0, verb_count=0). The leading `flags` byte surfaces truncation
    /// (`FLAG_TRUNCATED` ⇒ the projection overflowed a bound and the tail was clamped) so the reader learns
    /// of a silent drop. Returns the byte count written, clamped to `out.len` — a stream longer than one
    /// chunk is the wire's to page (it serializes once, then ships windows of the result). The crucial
    /// property: this only ever writes events the projection RECORDED, so a redacted subtree's bytes are
    /// absent because they were never `open`ed (omit-before-serialize).
    pub fn serialize(self: *const SemanticWire, out: []u8) usize {
        // Track truncation locally: starts from `overflowed` (an event/name/verb didn't fit the
        // sink's FixedBuf bounds) and gains a second source — names stored in the arena that are
        // longer than 255 bytes (the u8 wire field max) get clamped HERE, not in `open`. A name in
        // the range (255, NAME_CAP] fits the arena so `overflowed` stays false, but the wire byte
        // only holds 255 chars — the clamp must still raise FLAG_TRUNCATED so the reader learns.
        var trunc = self.overflowed;
        var w: usize = 0;
        const put = struct {
            fn b(buf: []u8, at: *usize, v: u8) void {
                if (at.* < buf.len) buf[at.*] = v;
                at.* += 1;
            }
        }.b;
        put(out, &w, 0); // flags byte placeholder — finalized at out[0] once `trunc` is known
        for (self.events[0..self.n]) |e| {
            put(out, &w, @intFromEnum(e.kind));
            put(out, &w, @intFromEnum(e.role));
            put(out, &w, stateByte(e.state));
            const nl: u8 = @intCast(@min(e.name.len, 255));
            if (nl < e.name.len) trunc = true; // serialize clamps this name — surface the drop
            put(out, &w, nl);
            var i: usize = 0;
            while (i < nl) : (i += 1) put(out, &w, e.name[i]);
            put(out, &w, @intCast(e.verbs.len));
            for (e.verbs) |v| put(out, &w, verbId(v));
        }
        if (out.len > 0) out[0] = if (trunc) FLAG_TRUNCATED else 0; // finalize the flags byte
        return @min(w, out.len); // bytes actually written (clamped); the true length is tracked by w
    }

    /// The serialized length WITHOUT a clamp — what the transport needs to size its paging. Same layout
    /// as `serialize` (incl. the leading flags byte), computed not written.
    pub fn serializedLen(self: *const SemanticWire) usize {
        var w: usize = 1; // the leading flags byte
        for (self.events[0..self.n]) |e| {
            w += 4; // kind, role, state, name_len
            w += @min(e.name.len, 255);
            w += 1; // verb_count
            w += e.verbs.len;
        }
        return w;
    }
};

/// A reader that walks a serialized event stream back into typed `Event`s — the consuming twin of
/// `SemanticWire.serialize`, for the agent/test side. Names point INTO the source buffer (no copy).
pub const Reader = struct {
    buf: []const u8,
    pos: usize = 0,
    verb_scratch: [MAX_VERBS]Verb = undefined,
    /// True iff the producer surfaced a clamp via the stream's `FLAG_TRUNCATED` header — the events that
    /// follow are a PREFIX of the projection (the tail was dropped at a `FixedBuf` bound). A consumer can
    /// flag the view as partial rather than treating a clamped tree as complete (the A4 surfacing).
    truncated: bool = false,

    pub fn init(buf: []const u8) Reader {
        // Consume the leading flags byte (see SemanticWire.serialize). An empty stream has no header — then
        // there were no events and nothing was truncated, so `truncated` stays false and `pos` stays 0.
        if (buf.len == 0) return .{ .buf = buf };
        return .{ .buf = buf, .pos = 1, .truncated = (buf[0] & SemanticWire.FLAG_TRUNCATED) != 0 };
    }

    /// Decode the next event, or null at end / on a truncated record. The returned `Event.verbs` points
    /// into this reader's own `verb_scratch`, so consume it before the next `next()`.
    pub fn next(self: *Reader) ?Event {
        if (self.pos + 4 > self.buf.len) return null;
        const kind = checkedEnum(EventKind, self.buf[self.pos]) orelse return null;
        const role = checkedEnum(Role, self.buf[self.pos + 1]) orelse return null;
        const state: State = stateFromByte(self.buf[self.pos + 2]);
        const nl: usize = self.buf[self.pos + 3];
        var p = self.pos + 4;
        if (p + nl > self.buf.len) return null;
        const name = self.buf[p .. p + nl];
        p += nl;
        if (p >= self.buf.len) return null;
        const vc: usize = self.buf[p];
        p += 1;
        if (p + vc > self.buf.len or vc > self.verb_scratch.len) return null;
        var vn: usize = 0;
        while (vn < vc) : (vn += 1) {
            self.verb_scratch[vn] = verbFromId(self.buf[p + vn]) orelse return null;
        }
        p += vc;
        self.pos = p;
        return .{ .kind = kind, .role = role, .state = state, .name = name, .verbs = self.verb_scratch[0..vn] };
    }
};

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;
const semanticView = @import("projection.zig").semanticView;
const controls = @import("../controls/controls.zig");
const TextBlock = controls.TextBlock;
const StackPanel = controls.StackPanel;
const Cap = core.Cap;
const Control = core.Control;

// A small fixture mirroring prismdemo's tree: a Run button (public invoke) plus a SECRET-gated field
// whose mere NAME must never reach a viewer without the cap (the redaction-before-serialize property).
// `kids` is CALLER-OWNED backing for the StackPanel's child slice — it must outlive `form`, so the
// fixture can't allocate an `&.{…}` temporary (it would dangle on return). The caller passes a `[2]`.
fn buildFixture(save: *TextBlock, secret: *TextBlock, kids: *[2]*Control, form: *StackPanel, secret_cap: Cap) void {
    save.* = TextBlock.init("Run");
    save.control.role = .button;
    save.control.name = "Run";
    save.control.actions = &.{.{ .verb = .invoke }}; // PUBLIC action
    secret.* = TextBlock.init("k");
    secret.control.role = .field;
    secret.control.name = "API key"; // the secret name that must be redacted
    secret.control.observe_cap = secret_cap; // unobservable without SECRET; NOT tombstoned ⇒ silence
    kids.* = .{ &save.control, &secret.control };
    form.* = StackPanel.init(kids);
}

test "SemanticWire: an owner/full-cap projection emits the button + its invoke verb structurally" {
    const SECRET: Cap = 7;
    var save: TextBlock = undefined;
    var secret: TextBlock = undefined;
    var kids: [2]*Control = undefined;
    var form: StackPanel = undefined;
    buildFixture(&save, &secret, &kids, &form, SECRET);

    var sink = SemanticWire{};
    semanticView(&form.control, .{ .held = &.{SECRET} }, &sink); // full authority

    // Find the button open event + assert it carries the .invoke verb as a TYPED value (not a string).
    var saw_button = false;
    var saw_secret = false;
    for (sink.slice()) |e| {
        if (e.kind == .open and e.role == .button and std.mem.eql(u8, e.name, "Run")) {
            saw_button = true;
            try testing.expectEqual(@as(usize, 1), e.verbs.len);
            try testing.expectEqual(Verb.invoke, e.verbs[0]);
        }
        if (e.kind == .open and e.role == .field and std.mem.eql(u8, e.name, "API key")) saw_secret = true;
    }
    try testing.expect(saw_button);
    try testing.expect(saw_secret); // the holder DOES see the secret field (it holds SECRET)
}

test "SemanticWire: redaction BEFORE serialize — a PUBLIC-only viewer's bytes never carry the secret name" {
    const SECRET: Cap = 7;
    var save: TextBlock = undefined;
    var secret: TextBlock = undefined;
    var kids: [2]*Control = undefined;
    var form: StackPanel = undefined;
    buildFixture(&save, &secret, &kids, &form, SECRET);

    var sink = SemanticWire{};
    semanticView(&form.control, .{}, &sink); // PUBLIC-only: holds no caps

    // The structural claim: the secret node was never `open`ed, so no event carries its name…
    for (sink.slice()) |e| {
        try testing.expect(!std.mem.eql(u8, e.name, "API key"));
    }
    // …and therefore its NAME bytes are absent from the serialized stream (omit-before-serialize). This
    // is the load-bearing property for crossing the wire: redaction is structural, not a post-filter.
    var buf: [512]u8 = undefined;
    const n = sink.serialize(&buf);
    try testing.expect(std.mem.indexOf(u8, buf[0..n], "API key") == null);
    // The public button's name + invoke verb DID make it onto the wire.
    try testing.expect(std.mem.indexOf(u8, buf[0..n], "Run") != null);

    // REVERT-PROOF (the omit-before-serialize guard): projecting the SAME tree with the SECRET cap puts
    // "API key" into the stream — so a green redaction test isn't a vacuous "the name was never there."
    var full = SemanticWire{};
    semanticView(&form.control, .{ .held = &.{SECRET} }, &full);
    var fbuf: [512]u8 = undefined;
    const fn_ = full.serialize(&fbuf);
    try testing.expect(std.mem.indexOf(u8, fbuf[0..fn_], "API key") != null);
}

test "SemanticWire: an attenuated verb is omitted from the wire (a hidden action can't be replayed)" {
    const ADMIN: Cap = 9;
    var btn = TextBlock.init("Delete");
    btn.control.role = .button;
    btn.control.name = "Delete";
    btn.control.actions = &.{.{ .verb = .invoke, .cap = ADMIN }}; // gated action

    var capless = SemanticWire{};
    semanticView(&btn.control, .{}, &capless);
    // The node is observable (PUBLIC) so it appears (open + close = 2 events for a leaf) — but the open
    // carries ZERO verbs (the invoke is attenuated away).
    try testing.expectEqual(@as(usize, 2), capless.n); // open, close
    try testing.expectEqual(EventKind.open, capless.events[0].kind);
    try testing.expectEqual(EventKind.close, capless.events[1].kind);
    try testing.expectEqual(@as(usize, 0), capless.events[0].verbs.len);

    var holder = SemanticWire{};
    semanticView(&btn.control, .{ .held = &.{ADMIN} }, &holder);
    try testing.expectEqual(@as(usize, 1), holder.events[0].verbs.len);
    try testing.expectEqual(Verb.invoke, holder.events[0].verbs[0]);
}

test "SemanticWire: a tombstoned redacted node emits a sealed marker (role only, no name)" {
    const SECRET: Cap = 3;
    var pw = TextBlock.init("k");
    pw.control.role = .field;
    pw.control.name = "password";
    pw.control.observe_cap = SECRET;
    pw.control.tombstone = true; // opted into existence-disclosure

    var sink = SemanticWire{};
    semanticView(&pw.control, .{}, &sink); // capless
    try testing.expectEqual(@as(usize, 1), sink.n);
    try testing.expectEqual(EventKind.tomb, sink.events[0].kind);
    try testing.expectEqual(Role.field, sink.events[0].role);
    // The seal carries no name — the secret stays hidden even while its existence is disclosed.
    var buf: [128]u8 = undefined;
    const n = sink.serialize(&buf);
    try testing.expect(std.mem.indexOf(u8, buf[0..n], "password") == null);
}

test "SemanticWire A4: MAX_VERBS covers the full Verb cardinality (no verb under-reported on the wire)" {
    // The comptime invariant in source guarantees the build fails if MAX_VERBS < cardinality; this pins the
    // RUNTIME consequence: a node offering EVERY verb (each cap-held) discloses all of them on the wire —
    // discovery never under-reports a verb the invoke path would still enforce.
    comptime try testing.expect(MAX_VERBS >= @typeInfo(Verb).@"enum".fields.len);

    const ALLCAP: Cap = 1;
    var btn = TextBlock.init("All");
    btn.control.role = .button;
    btn.control.name = "All";
    // One action per Verb, all gated on the same held cap — a node that legitimately offers every verb.
    const acts = [_]Action{
        .{ .verb = .invoke, .cap = ALLCAP },
        .{ .verb = .toggle, .cap = ALLCAP },
        .{ .verb = .set_value, .cap = ALLCAP },
        .{ .verb = .focus, .cap = ALLCAP },
        .{ .verb = .scroll, .cap = ALLCAP },
        .{ .verb = .text, .cap = ALLCAP }, // S4/B′: the free-form keystroke affordance verb
    };
    btn.control.actions = &acts;

    var sink = SemanticWire{};
    semanticView(&btn.control, .{ .held = &.{ALLCAP} }, &sink);
    try testing.expect(!sink.overflowed); // every verb fit — no silent clamp
    try testing.expectEqual(@typeInfo(Verb).@"enum".fields.len, sink.events[0].verbs.len); // ALL verbs disclosed
}

test "SemanticWire A4: truncation is SURFACED across the wire (FLAG_TRUNCATED ⇒ Reader.truncated)" {
    // Force an overflow: a node whose name exceeds NAME_CAP clamps the arena ⇒ sink.overflowed. The
    // serialized stream's header byte must carry FLAG_TRUNCATED so a reader paging the bytes LEARNS of the
    // clamp (the A4 surfacing — without it a truncated tree is indistinguishable from a short one).
    var huge_name: [NAME_CAP + 8]u8 = undefined;
    @memset(&huge_name, 'x');
    var tb = TextBlock.init("x");
    tb.control.role = .label;
    tb.control.name = &huge_name; // overflows the name arena ⇒ clamp ⇒ overflowed
    var sink = SemanticWire{};
    semanticView(&tb.control, .{}, &sink);
    try testing.expect(sink.overflowed); // the producer saw the clamp

    var buf: [NAME_CAP + 64]u8 = undefined;
    const n = sink.serialize(&buf);
    try testing.expect((buf[0] & SemanticWire.FLAG_TRUNCATED) != 0); // the wire byte carries the flag
    const rd = Reader.init(buf[0..n]);
    try testing.expect(rd.truncated); // …and the reader surfaces it

    // REVERT-PROOF: a tree that FITS sets no flag, so the surfacing isn't a vacuous "always truncated".
    var small = TextBlock.init("ok");
    small.control.role = .label;
    small.control.name = "ok";
    var fit = SemanticWire{};
    semanticView(&small.control, .{}, &fit);
    try testing.expect(!fit.overflowed);
    var fbuf: [128]u8 = undefined;
    const fnn = fit.serialize(&fbuf);
    try testing.expect((fbuf[0] & SemanticWire.FLAG_TRUNCATED) == 0);
    try testing.expect(!Reader.init(fbuf[0..fnn]).truncated);
}

test "SemanticWire A4: name in (255, NAME_CAP) range — serialize clamp surfaces FLAG_TRUNCATED" {
    // A name of 256 bytes fits the arena (NAME_CAP=1024) so `open` records it without setting
    // `overflowed` — no FixedBuf clamp. But `serialize` packs name_len as a u8, so it clamps to
    // 255. Before this fix that clamp was silent: FLAG_TRUNCATED was written from `overflowed`
    // (false) BEFORE the loop, so the reader got a partial name with no truncation signal.
    // After the fix: serialize detects `nl < e.name.len`, raises `trunc`, and writes FLAG_TRUNCATED
    // at out[0] AFTER the loop — the reader learns the name was clipped.
    var medium_name: [256]u8 = undefined;
    @memset(&medium_name, 'a');
    var tb = TextBlock.init("x");
    tb.control.role = .label;
    tb.control.name = &medium_name; // 256 bytes: fits arena, exceeds u8 wire field
    var sink = SemanticWire{};
    semanticView(&tb.control, .{}, &sink);
    try testing.expect(!sink.overflowed); // the arena did NOT clamp — overflowed is false here

    var buf: [NAME_CAP + 64]u8 = undefined;
    const n = sink.serialize(&buf);
    try testing.expect((buf[0] & SemanticWire.FLAG_TRUNCATED) != 0); // serialize clamp must set the flag
    const rd = Reader.init(buf[0..n]);
    try testing.expect(rd.truncated); // reader sees truncation

    // REVERT-PROOF: a name of exactly 255 bytes fits the wire field — no flag.
    var fit_name: [255]u8 = undefined;
    @memset(&fit_name, 'b');
    var tb2 = TextBlock.init("x");
    tb2.control.role = .label;
    tb2.control.name = &fit_name;
    var fit = SemanticWire{};
    semanticView(&tb2.control, .{}, &fit);
    try testing.expect(!fit.overflowed);
    var fbuf: [NAME_CAP + 64]u8 = undefined;
    const fn2 = fit.serialize(&fbuf);
    try testing.expect((fbuf[0] & SemanticWire.FLAG_TRUNCATED) == 0);
    try testing.expect(!Reader.init(fbuf[0..fn2]).truncated);
}

test "SemanticWire: serialize → Reader round-trips the typed event stream" {
    const SECRET: Cap = 7;
    var save: TextBlock = undefined;
    var secret: TextBlock = undefined;
    var kids: [2]*Control = undefined;
    var form: StackPanel = undefined;
    buildFixture(&save, &secret, &kids, &form, SECRET);

    var sink = SemanticWire{};
    semanticView(&form.control, .{ .held = &.{SECRET} }, &sink);
    var buf: [512]u8 = undefined;
    const n = sink.serialize(&buf);
    try testing.expectEqual(sink.serializedLen(), n); // it fit; len matches

    // Decode it back and assert the button + its verb survive the byte trip as typed values.
    var rd = Reader.init(buf[0..n]);
    var saw_button_invoke = false;
    var count: usize = 0;
    while (rd.next()) |e| {
        count += 1;
        if (e.kind == .open and e.role == .button and std.mem.eql(u8, e.name, "Run")) {
            try testing.expectEqual(@as(usize, 1), e.verbs.len);
            try testing.expectEqual(Verb.invoke, e.verbs[0]);
            saw_button_invoke = true;
        }
    }
    try testing.expectEqual(sink.n, count); // every emitted event decoded
    try testing.expect(saw_button_invoke);
}
