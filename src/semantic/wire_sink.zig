//! `SemanticWire` — a projection sink that emits the cap-gated semantic tree as TYPED, structured
//! events (NOT a flat text outline, unlike `text_sink.zig`'s `SemanticText`). This is the sink that
//! crosses a process boundary: an agent reads the PROJECTED events (which nodes/verbs it may see),
//! never the raw tree and never a cap id it could replay. The structural payoff that makes this safe
//! to put on a wire is inherited unchanged from `projection.semanticView`: an unobservable + un-
//! tombstoned subtree is NEVER walked, so its bytes NEVER enter this sink — redaction happens BEFORE
//! serialization, by construction (the omit-before-serialize property the host tests below pin).
//!
//! Wire shape (the "structured, not text" requirement): the sink buffers a sequence of fixed-layout
//! `Event`s. Each carries a typed tag (`open`/`tomb`/`close`/`layer`), the node's `role`/`state` (packed
//! enums/bits, not their `@tagName`), a length-prefixed `name`, `id` and live `value`, a typed value, and
//! the cap-ATTENUATED verb set (only the verbs the viewer's caps satisfy — attenuated once by the
//! projection, handed to every sink as a `VerbSet`, written here as enum ids). The verbs go out in `Verb` enum
//! order, each once, not in the author's action order; nothing reads the first verb as the primary one.
//! `serialize` packs the buffered events into a byte stream a transport pages; `Reader` walks that
//! stream back into typed events. The Enix side (`wire/display.zig` `WIN_SEM_READ`) pages this byte
//! stream one chunk per round-trip because a whole tree overflows the 56-byte IPC payload — exactly
//! the paging `WIN_LIST_REQ` already does for the 8-window list.

const std = @import("std");
const core = @import("../core/core.zig");
const unicode = @import("../text/unicode.zig");
const Role = core.Role;
const State = core.State;
const Verb = core.Verb;
const VerbSet = core.VerbSet;
const FixedBuf = core.FixedBuf;
const SliceBuf = core.SliceBuf;
const SemanticValue = core.SemanticValue;
pub const ID_MAX = core.ID_MAX; // max automation-id bytes on the wire (re-exported for readers)

/// The typed event tag. A projection is a pre-order stream of these, mirroring the open/tomb/close/layer
/// shape `semanticView` drives — but as a value an agent reads, not a rendered line. `layer` introduces a
/// floating overlay entry's subtree, after the base tree (Enix's semantic-ui.md "What floats above the tree").
pub const EventKind = enum(u8) { open = 1, tomb = 2, close = 3, layer = 4 };

/// One structured projection event. `name` is a SLICE into the sink's own name arena (valid for the
/// sink's lifetime); the byte serializer length-prefixes it. `verbs` are the cap-ATTENUATED verbs the
/// viewer may invoke — the viewer never sees a verb whose cap it doesn't hold (the projection IS the
/// boundary). `tomb`/`close` carry only `role`; `open` carries the full descriptor; `layer` carries only
/// `keys`.
pub const Event = struct {
    kind: EventKind,
    /// `layer` only: this floating entry is the KEY OWNER — the one entry every projection routes keys to
    /// (`OverlayLayer.keyOwner`), whatever the window's focus. At most one layer in a stream carries it.
    keys: bool = false,
    role: Role = .group,
    state: State = .{},
    name: []const u8 = "",
    /// The author-assigned automation id ("" = none) — the act-wire address (`Control.id`). Only an
    /// `open` event carries one; a tomb never does (a sealed node's id is not disclosed).
    id: []const u8 = "",
    /// The node's LIVE display value ("" = none / not applicable) — DISTINCT from `name` (the author's
    /// static label/identity). Sourced from `Control.nativeWidget().text` when the control has one
    /// (a `TextInput`'s live typed buffer, a `Checkbox`'s label, …); `name` never changes on edit, so
    /// without this a viewer paging the projection could never observe a field's typed content — only
    /// its static caption. Same redaction/mask discipline as everything else on this event: sourced from
    /// the SAME `widgetFn` the pixel/mask paths already trust (a masked `TextInput` reports stars here
    /// too, never the secret).
    value: []const u8 = "",
    verbs: []const Verb = &.{},
    /// The control's own DECLARED current value as a typed property (core/control.zig's
    /// `SemanticValue`) — general mechanism, not restricted to `.edit`-kind widgets (unlike `value`
    /// above). Sourced from `Control.vtable.semanticValue`; `.none` for a control that doesn't
    /// implement it. Only an `open` event carries a non-`.none` value; `tomb`/`close` are always `.none`
    /// (a sealed node discloses no content, and a close carries no node at all).
    typed: SemanticValue = .none,
};

/// Wire-encoded discriminant for `SemanticValue`'s variants — kept as a distinct u8 (not the Zig union
/// tag's in-memory layout) for the same reason `verbId` exists: a serializer must never leak the
/// in-process enum/union layout to a reader on the other side of the wire.
pub const ValueTag = enum(u8) { none = 0, date = 1, index = 2, text = 3 };

/// Wire-encoded verb id: the `Verb` enum's integer tag, stable on the wire. Kept as a distinct u8 so
/// a serializer never leaks the prism in-process enum layout assumption to a reader on the other side.
pub fn verbId(v: Verb) u8 {
    return @backingInt(v);
}
pub fn verbFromId(id: u8) ?Verb {
    return std.enums.fromInt(Verb, id);
}

comptime {
    // `stateByte`/`stateFromByte` name each `TreeState` flag: a flag added there has no wire bit until they say so.
    if (@typeInfo(core.TreeState).@"struct".field_names.len != 5) @compileError("TreeState gained or lost a flag: extend stateByte/stateFromByte (and bump the wire/mirror versions)");
}

/// Pack the `State` flags into a single wire byte (bits 0-4 the five bool flags, bit 5 `expanded` is known, bit 6 its value; the wire carries a
/// full byte so the layout stays fixed even if a bit is added). `stateFromByte` is the inverse, and refuses
/// a byte with a bit this layout does not define (no honest producer writes one).
pub fn stateByte(s: State) u8 {
    var b = @as(u8, @intFromBool(s.focused)) | @as(u8, @intFromBool(s.tree.disabled)) << 1 | @as(u8, @intFromBool(s.tree.checked)) << 2 |
        @as(u8, @intFromBool(s.tree.selected)) << 3 | @as(u8, @intFromBool(s.tree.hovered)) << 4;
    if (s.tree.expanded) |e| b |= 0x20 | @as(u8, @intFromBool(e)) << 6; // bit 5: a disclosure; bit 6: its value
    return b;
}
pub fn stateFromByte(b: u8) ?State {
    if (b >> 7 != 0) return null;
    if (b & 0x40 != 0 and b & 0x20 == 0) return null; // a value with no disclosure flag
    return .{ .focused = b & 1 != 0, .tree = .{ .disabled = b & 2 != 0, .checked = b & 4 != 0, .selected = b & 8 != 0, .hovered = b & 16 != 0, .expanded = if (b & 0x20 != 0) b & 0x40 != 0 else null } };
}

/// The structured-wire sink. Buffers typed events (the `open`/`tomb`/`close` calls the projection
/// drives) plus a name arena, all in fixed `.bss` (no allocator — every prism consumer is allocator-
/// free). `MAX_EVENTS`/`NAME_CAP`/`MAX_VERBS` bound a tree; an overflow clamps (drops the surplus tail)
/// rather than faulting, the `FixedBuf` discipline. `serialize` writes the buffered events into a byte
/// stream the wire pages; the bytes of a redacted subtree are never present because the projection
/// never `open`ed it.
pub const MAX_EVENTS = 64;
pub const NAME_CAP = 1024;
/// The longest value the wire carries: its length field is one byte. A value is cut here, at a scalar boundary, BEFORE it enters
/// the tree-wide name arena: a TextArea's whole text is its value, and a kilobyte of it would fill the arena and starve every
/// later node of its name and id.
pub const VALUE_MAX: usize = std.math.maxInt(u8);

/// `v` cut to `VALUE_MAX` at a scalar boundary.
pub fn clampValue(v: []const u8) []const u8 {
    return unicode.cutScalar(v, VALUE_MAX);
}
/// Max attenuated verbs a node may carry on the wire: the `Verb` cardinality, so a node offering every verb
/// discloses every verb (a `VerbSet` cannot hold more). It follows the enum, never a number to keep in step.
pub const MAX_VERBS = @typeInfo(Verb).@"enum".field_names.len;

pub const SemanticWire = struct {
    events: [MAX_EVENTS]Event = undefined,
    n: usize = 0,
    names: FixedBuf(NAME_CAP) = .{},
    /// Automation ids live in their OWN arena, sized for `MAX_EVENTS` ids of the longest legal length, so
    /// no number of long names/values can starve a later node's id (an id that cannot be stored withholds
    /// the node's verbs). An id is at most `ID_MAX` bytes and an event at most one, so it always fits.
    ids: FixedBuf(MAX_EVENTS * ID_MAX) = .{},
    // Per-event verb storage (flat, indexed by event): a small fixed scratch so `Event.verbs` points
    // into stable backing for the sink's lifetime (the projection's `actions` slice is transient).
    verb_buf: [MAX_EVENTS][MAX_VERBS]Verb = undefined,
    overflowed: bool = false, // an event/name/verb didn't fit — the projection exceeded the bounds
    bad_id: bool = false, // an authoring defect: an actable node without a usable id, or an oversize id

    /// Project-sink: an observable node. Records a typed `open` event with the role/state/name/id and
    /// the cap-ATTENUATED verbs (only those `caps` satisfies). Name and id are copied into the arena so
    /// the event outlives the walk; a clamp on any bound sets `overflowed` (the reader can see truncation).
    ///
    /// THE ID AUTHORING GATE (Enix's semantic-ui.md §Relocation, ruled 2026-07-10) is enforced HERE, at emit:
    /// an ACTION-BEARING node whose id is missing or over `ID_MAX` is an authoring defect — its verbs
    /// are NOT disclosed (an unaddressable control must never be advertised as actable: fail-closed)
    /// and the stream is flagged `FLAG_BAD_ID`. An oversize id on ANY node is dropped whole, never
    /// truncated (a clipped id could collide with a sibling's), and likewise flagged.
    pub fn open(self: *SemanticWire, role: Role, name: []const u8, id: []const u8, state: State, verbs: VerbSet, actable: bool, value: []const u8, typed: SemanticValue) void {
        if (self.n >= MAX_EVENTS) {
            self.overflowed = true;
            return;
        }
        // Copy the name into the arena (the projection's `name` slice is the live tree's, transient).
        const stored = self.names.push(name);
        if (stored.len != name.len) self.overflowed = true; // the arena clamped

        // The id: validated, then copied into its own arena (never the name arena — see `ids`), whole or
        // not at all: a clipped id ("deleteall" -> "del") could collide with a sibling's. An oversize id is
        // dropped and flagged, and (below) its node's verbs withheld.
        var stored_id: []const u8 = "";
        if (id.len > ID_MAX) {
            self.bad_id = true; // oversize ⇒ dropped whole + flagged
        } else if (id.len > 0) {
            stored_id = self.ids.push(id);
            if (stored_id.len != id.len) { // unreachable by the arena's sizing; fail closed if it ever is
                stored_id = "";
                self.bad_id = true;
                self.overflowed = true;
            }
        }
        const id_ok = stored_id.len > 0;

        // The live value: same arena, same clamp discipline as `name` — no authoring gate (unlike the
        // id, an absent/empty value is simply "this node has no live content", never an authoring defect).
        const clamped = clampValue(value);
        if (clamped.len != value.len) self.overflowed = true; // cut to the wire's one-byte length: surfaced as FLAG_TRUNCATED
        const stored_value = self.names.push(clamped);
        if (stored_value.len != clamped.len) self.overflowed = true; // the arena clamped

        // The typed value's own text/label payload (if any) — same arena, same clamp discipline: a
        // `SemanticValue.date` carries no separate bytes to copy, but `.text`/a non-empty `.index.label`
        // are transient slices from the projected tree, so they get the same arena-copy `name`/`id`/`value`
        // already need to outlive the walk.
        const stored_typed: SemanticValue = switch (typed) {
            .none => .none,
            .date => |d| .{ .date = d },
            .index => |ix| blk: {
                const stored_label = self.names.push(ix.label);
                if (stored_label.len != ix.label.len) self.overflowed = true;
                break :blk .{ .index = .{ .index = ix.index, .count = ix.count, .label = stored_label } };
            },
            .text => |t| blk: {
                const stored_text = self.names.push(t);
                if (stored_text.len != t.len) self.overflowed = true;
                break :blk .{ .text = stored_text };
            },
        };

        // The projection already attenuated `verbs` by the viewer's caps (a verb it does not hold is never
        // here, so a hidden action can't be replayed). The id gate rides in front: an actable node with
        // no usable id discloses NO verbs at all.
        var vbuf = &self.verb_buf[self.n];
        var vn: usize = 0;
        if (actable and !id_ok) {
            self.bad_id = true; // actable but unaddressable — refuse to advertise it as actable
        } else {
            var it = verbs.iterator();
            while (it.next()) |v| {
                vbuf[vn] = v;
                vn += 1;
            }
        }
        self.events[self.n] = .{ .kind = .open, .role = role, .state = state, .name = stored, .id = stored_id, .value = stored_value, .verbs = vbuf[0..vn], .typed = stored_typed };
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

    /// Project-sink: a floating overlay entry's subtree follows (`keys` = it owns the keyboard). The
    /// projection emits one only with an entry root behind it, so a marker never stands alone except at a
    /// `FLAG_TRUNCATED` clamp. Occupies an event slot like any event (the count clamp covers it).
    pub fn layer(self: *SemanticWire, keys: bool) void {
        if (self.n >= MAX_EVENTS) {
            self.overflowed = true;
            return;
        }
        self.events[self.n] = .{ .kind = .layer, .keys = keys };
        self.n += 1;
    }

    pub fn slice(self: *const SemanticWire) []const Event {
        return self.events[0..self.n];
    }

    /// Wire header flag bits (the stream's first byte). `truncated` has TWO meanings, both "the stream does not
    /// carry everything the tree had": events were dropped (a PREFIX of the projection), or a name/value/label
    /// was cut (arena full, or longer than the wire's one-byte length, 255) while the node itself is present.
    /// It surfaces a producer-side clamp ACROSS the wire — without it, a clamp is silent to a
    /// reader paging the bytes, so it can't tell a short tree from a truncated one (the A4 surfacing gap).
    pub const FLAG_TRUNCATED: u8 = 1 << 0;
    /// An authoring defect was refused at emit: an action-bearing node lacked a usable automation id (its
    /// verbs were withheld), or a node's id exceeded `ID_MAX` (dropped whole). Surfaced so a consumer/test
    /// can tell "this tree is honestly verb-less" from "this tree's author forgot an id".
    pub const FLAG_BAD_ID: u8 = 1 << 1;

    /// Wire flag bits of a `layer` record's one payload byte. Any other bit set is a malformed record.
    pub const LAYER_KEYS: u8 = 1 << 0;

    /// The stream's format version, carried IN the stream (byte 1 = `VERSION_BYTE`). Bump it with ANY
    /// change to the per-event layout below. 3: the state byte's bits 5-6 (a disclosure's `expanded`, 01M970B90); 2: the `layer` record (a floating overlay entry follows —
    /// 01M28TCAF); 1: the first versioned layout.
    pub const WIRE_VERSION: u8 = 3;
    /// Byte 1 of every stream: the version with the high bit set. The high bit is what makes a reader
    /// FAIL CLOSED across a layout change in both directions: a current reader rejects any version byte
    /// but its own (`Reader.bad_version`), and a reader written before the stream carried a version reads
    /// byte 1 as the first event's `kind`, where no `EventKind` has ever had — or will have — the high
    /// bit, so its first decode fails instead of misparsing the stream (01M28T85G RISK 12).
    pub const VERSION_BYTE: u8 = 0x80 | WIRE_VERSION;

    /// Serialize the buffered events into `out` as a compact byte stream the transport pages. Layout:
    ///   [flags:u8][version:u8 = VERSION_BYTE] then, per event:
    ///   [kind:u8][role:u8][state:u8][name_len:u8][name…][id_len:u8][id…][value_len:u8][value…]
    ///   [verb_count:u8][verb:u8…][value_tag:u8][value_payload…]
    /// (tomb/close carry name_len=0, id_len=0, value_len=0, verb_count=0, value_tag=0/none), EXCEPT a
    /// `layer` record, which is exactly `[kind = 4][flags:u8]` (`LAYER_KEYS`; no role, no payload). The
    /// `value_tag` byte (`ValueTag`) selects the typed-value payload shape: `none` = no payload;
    /// `date` = `[year_lo][year_hi][month][day]` (4 bytes, year little-endian u16); `index` =
    /// `[index:u32 LE][count:u32 LE][label_len:u8][label…]`; `text` = `[len:u8][bytes…]`.
    /// VERSIONING (the contract c-abi.md §10 states for the C ABI's `prism_tree_semantic`): the per-event
    /// layout is POSITIONAL, so it is not forward-compatible field by field — instead the stream names its
    /// own layout in the version byte, and a layout change bumps `WIRE_VERSION`. A reader that meets a
    /// version it doesn't know rejects the whole stream (fail-closed), never "best effort"; an older
    /// reader that predates the version byte fails closed too (see `VERSION_BYTE`). Only the leading
    /// `flags` byte is an extensible bitset a reader may consult without knowing every bit. It surfaces
    /// truncation (`FLAG_TRUNCATED` ⇒ the projection overflowed a bound and the tail was clamped) and the
    /// id authoring gate (`FLAG_BAD_ID`) so the reader learns of a silent drop. Returns the byte count
    /// written, clamped to `out.len` — a stream longer than one chunk is the wire's to page (it serializes
    /// once, then ships windows of the result). The crucial property: this only ever writes events the
    /// projection RECORDED, so a redacted subtree's bytes are absent because they were never `open`ed
    /// (omit-before-serialize).
    pub fn serialize(self: *const SemanticWire, out: []u8) usize {
        // Track truncation locally: starts from `overflowed` (an event/name/verb didn't fit the
        // sink's FixedBuf bounds) and gains a second source — names stored in the arena that are
        // longer than 255 bytes (the u8 wire field max) get clamped HERE, not in `open`. A name in
        // the range (255, NAME_CAP] fits the arena so `overflowed` stays false, but the wire byte
        // only holds 255 chars — the clamp must still raise FLAG_TRUNCATED so the reader learns.
        // (Ids never hit that clamp: `open` bounds them to ID_MAX ≤ 255 or drops them.)
        var trunc = self.overflowed;
        // A byte-budget clamp cuts at a BYTE, not a scalar (the reader refuses a stream cut mid-record);
        // the clamp is the buffer's `put`, the scalar floor never moves a one-byte write.
        var w = SliceBuf.init(out);
        w.put(&.{0}); // flags byte placeholder — finalized at out[0] once `trunc` is known
        w.put(&.{VERSION_BYTE});
        for (self.events[0..self.n]) |e| {
            w.put(&.{@backingInt(e.kind)});
            if (e.kind == .layer) {
                w.put(&.{if (e.keys) LAYER_KEYS else 0});
                continue;
            }
            w.put(&.{@backingInt(e.role)});
            w.put(&.{stateByte(e.state)});
            const nl: u8 = @intCast(@min(e.name.len, 255));
            if (nl < e.name.len) trunc = true; // serialize clamps this name — surface the drop
            w.put(&.{nl});
            putBytes(&w, e.name[0..nl]);
            w.put(&.{@intCast(e.id.len)}); // ≤ ID_MAX by the open() gate
            putBytes(&w, e.id);
            const vl: u8 = @intCast(@min(e.value.len, 255));
            if (vl < e.value.len) trunc = true; // serialize clamps this value — surface the drop
            w.put(&.{vl});
            putBytes(&w, e.value[0..vl]);
            w.put(&.{@intCast(e.verbs.len)});
            for (e.verbs) |v| w.put(&.{verbId(v)});
            switch (e.typed) {
                .none => w.put(&.{@backingInt(ValueTag.none)}),
                .date => |d| {
                    w.put(&.{@backingInt(ValueTag.date)});
                    putInt(&w, u16, d.year);
                    w.put(&.{ @backingInt(d.month), d.day });
                },
                .index => |ix| {
                    w.put(&.{@backingInt(ValueTag.index)});
                    putInt(&w, u32, ix.index);
                    putInt(&w, u32, ix.count);
                    const ll: u8 = @intCast(@min(ix.label.len, 255));
                    if (ll < ix.label.len) trunc = true; // serialize clamps this label — surface the drop
                    w.put(&.{ll});
                    putBytes(&w, ix.label[0..ll]);
                },
                .text => |t| {
                    w.put(&.{@backingInt(ValueTag.text)});
                    const tl: u8 = @intCast(@min(t.len, 255));
                    if (tl < t.len) trunc = true; // serialize clamps this text — surface the drop
                    w.put(&.{tl});
                    putBytes(&w, t[0..tl]);
                },
            }
        }
        var flags: u8 = 0;
        if (trunc) flags |= FLAG_TRUNCATED;
        if (self.bad_id) flags |= FLAG_BAD_ID;
        if (out.len > 0) out[0] = flags; // finalize the flags byte
        return w.len; // bytes actually written (clamped to `out.len`)
    }

    /// Bytewise (not scalar-aware): a name is clamped at 255 BYTES, and the reader decodes by length.
    fn putBytes(w: *SliceBuf, bytes: []const u8) void {
        for (bytes) |c| w.put(&.{c});
    }
    fn putInt(w: *SliceBuf, comptime T: type, v: T) void {
        var b: [@sizeOf(T)]u8 = undefined;
        std.mem.writeInt(T, &b, v, .little);
        putBytes(w, &b);
    }

    /// The serialized length WITHOUT a clamp — what the transport needs to size its paging. Same layout
    /// as `serialize` (incl. the leading flags byte), computed not written.
    pub fn serializedLen(self: *const SemanticWire) usize {
        var w: usize = 2; // the leading flags + version bytes
        for (self.events[0..self.n]) |e| {
            if (e.kind == .layer) {
                w += 2; // kind, flags
                continue;
            }
            w += 4; // kind, role, state, name_len
            w += @min(e.name.len, 255);
            w += 1; // id_len
            w += e.id.len;
            w += 1; // value_len
            w += @min(e.value.len, 255);
            w += 1; // verb_count
            w += e.verbs.len;
            w += 1; // value_tag
            switch (e.typed) {
                .none => {},
                .date => w += 4,
                .index => |ix| w += 8 + 1 + @min(ix.label.len, 255),
                .text => |t| w += 1 + @min(t.len, 255),
            }
        }
        return w;
    }
};

/// Validate that every `open` event's non-empty id is UNIQUE within the stream — the consumer-side half
/// of the id contract (Enix's semantic-ui.md §Relocation): a duplicate id makes "which one did you mean"
/// ambiguous, so the consumer rejects the WHOLE stream fail-closed rather than tiebreaking. Walks only
/// as far as the stream decodes — pair with a full-decode validity check (the store's `decodes`). More
/// distinct ids than `MAX_EVENTS` (impossible for an honest producer, whose sink is so bounded) is also
/// a reject: a stream too big to validate is not validated-by-assumption.
pub fn streamIdsUnique(buf: []const u8) bool {
    var ids: [MAX_EVENTS][]const u8 = undefined;
    var n: usize = 0;
    var rd = Reader.init(buf);
    while (rd.next()) |e| {
        if (e.kind != .open or e.id.len == 0) continue;
        for (ids[0..n]) |seen| {
            if (std.mem.eql(u8, seen, e.id)) return false; // duplicate ⇒ reject wholesale
        }
        if (n >= ids.len) return false; // more ids than any honest producer can emit
        ids[n] = e.id; // points into `buf` — stable for this walk
        n += 1;
    }
    return true;
}

/// Is `buf` a stream `SemanticWire.serialize` could have produced? The consumer-side STRUCTURAL
/// validity check a trust boundary runs before interpreting foreign bytes (the Enix compositor's
/// `compositor_sem_store.decodes` IS this function). Byte-level decoding alone is not enough: a
/// positional layout read with the wrong field set can land on valid enum tags and in-bound lengths and
/// consume the buffer exactly — a stream from a producer one wire-shape behind is then silently MISPARSED
/// into different events rather than refused (01M28SJNJ: a pre-value-field `Run` button + close decoded
/// as ONE open with three verbs). So this checks every property the encoder guarantees:
///   - every byte decodes through `Reader` and the walk consumes the WHOLE buffer (no trailing garbage);
///   - `open`/`close` NEST: each `close` ends the innermost open node and carries ITS role (a close with
///     no open, or with another node's role, is unrepresentable — `semanticView` closes every node it
///     opens, with the same role);
///   - a `tomb`/`close` carries no payload (no name/id/value/verbs/typed value, state 0) — `tomb()`/
///     `close()` record only a role;
///   - the FOREST shape `semanticView` emits (Enix's semantic-ui.md "What floats above the tree"): at most ONE
///     un-marked top-level subtree (the base root, an `open` or a `tomb`), then any number of `layer`
///     records, each at the top level, each followed by exactly one subtree (an entry root: `open…close`
///     or a `tomb`). A `layer` never appears inside a node, never after a sealed (tombed) base — an entry
///     projects only from an OPENED anchor, and no anchor is visible under a sealed root — never
///     directly after another `layer`, and at most one carries `keys` (one key owner);
///   - every opened node is closed, and no `layer` is left without its subtree — UNLESS the header
///     carries `FLAG_TRUNCATED`. The event-count clamp (any event past `MAX_EVENTS`) drops a SUFFIX, so an
///     honest truncated stream is a well-formed PREFIX that may end inside open nodes or right after a
///     marker; the flag is exactly how the producer says so.
///     Without the flag no honest producer ends inside a node (the byte-budget clamp in `serialize` does
///     not set it, so an `out.len`-clamped stream is refused here whether the cut lands mid-record or on
///     a record boundary — Enix's semantic-ui.md's "the byte-budget clamp pages EMPTY").
/// Nesting deeper than `MAX_EVENTS` is refused (no honest producer's sink holds that many events). An
/// empty buffer is valid (nothing was projected). Pair with `streamIdsUnique` for the id contract.
pub fn streamWellFormed(buf: []const u8) bool {
    if (buf.len == 0) return true;
    var open_roles: [MAX_EVENTS]Role = undefined;
    var depth: usize = 0;
    var roots: usize = 0; // top-level subtrees begun so far: the base, then one per layer
    var base_opened = false; // the base root was an `open` (only then can a layer follow)
    var pending_layer = false; // a `layer` was read and its subtree has not begun
    var keys_seen = false;
    var rd = Reader.init(buf);
    while (rd.next()) |e| {
        // A top-level subtree begins: the base (the first one, un-marked) or a marked entry.
        if (depth == 0 and (e.kind == .open or e.kind == .tomb)) {
            if (roots > 0 and !pending_layer) return false; // a second root with no layer before it
            if (roots == 0) base_opened = e.kind == .open;
            pending_layer = false;
            roots += 1;
        }
        switch (e.kind) {
            .layer => {
                if (depth != 0 or roots == 0 or !base_opened or pending_layer) return false;
                if (e.keys) {
                    if (keys_seen) return false; // two key owners
                    keys_seen = true;
                }
                pending_layer = true;
            },
            .open => {
                if (depth >= open_roles.len) return false;
                open_roles[depth] = e.role;
                depth += 1;
            },
            .tomb, .close => {
                const empty = e.name.len == 0 and e.id.len == 0 and e.value.len == 0 and e.verbs.len == 0 and
                    std.meta.activeTag(e.typed) == .none and stateByte(e.state) == 0;
                if (!empty) return false;
                if (e.kind == .close) {
                    if (depth == 0) return false; // a close with nothing open
                    depth -= 1;
                    if (open_roles[depth] != e.role) return false; // closes some OTHER node
                }
            },
        }
    }
    if (rd.pos != buf.len) return false; // a record failed to decode — the walk stopped short
    return (depth == 0 and !pending_layer) or rd.truncated;
}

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
    /// True iff the producer refused an id authoring defect (`FLAG_BAD_ID`): an actable node's verbs
    /// were withheld for want of a usable id, or an oversize id was dropped.
    bad_id: bool = false,
    /// True iff the stream's version byte is missing or isn't `SemanticWire.VERSION_BYTE` — a layout this
    /// reader doesn't know. The whole stream is rejected: `next` yields nothing and `pos` stays short of
    /// the end, so a full-decode check (`pos == buf.len`) fails too (01M28T85G RISK 12).
    bad_version: bool = false,

    pub fn init(buf: []const u8) Reader {
        // Consume the leading flags + version bytes (see SemanticWire.serialize). An empty stream has no
        // header — then there were no events and nothing was truncated, so the flags stay false and `pos`
        // stays 0 (== len: trivially fully decoded).
        if (buf.len == 0) return .{ .buf = buf };
        const flags = buf[0];
        if (buf.len < 2 or buf[1] != SemanticWire.VERSION_BYTE) return .{ .buf = buf, .bad_version = true };
        return .{
            .buf = buf,
            .pos = 2,
            .truncated = (flags & SemanticWire.FLAG_TRUNCATED) != 0,
            .bad_id = (flags & SemanticWire.FLAG_BAD_ID) != 0,
        };
    }

    /// Decode the next event, or null at end / on a truncated record / on an unknown stream version. An
    /// `id_len` over `ID_MAX` is a malformed record (no honest producer emits one — see the open() gate),
    /// so it fails the decode exactly like a garbage enum tag: fail-closed, never "best effort". The
    /// returned `Event.verbs` points into this reader's own `verb_scratch`, so consume it before the next
    /// `next()`; `name`/`id` point into the source buffer.
    pub fn next(self: *Reader) ?Event {
        if (self.bad_version) return null;
        if (self.pos >= self.buf.len) return null;
        const kind = std.enums.fromInt(EventKind, self.buf[self.pos]) orelse return null;
        if (kind == .layer) {
            // `[kind][flags]`: a flag this layout does not define is a record no honest producer wrote.
            if (self.pos + 2 > self.buf.len) return null;
            const flags = self.buf[self.pos + 1];
            if (flags & ~SemanticWire.LAYER_KEYS != 0) return null;
            self.pos += 2;
            return .{ .kind = .layer, .keys = flags & SemanticWire.LAYER_KEYS != 0 };
        }
        if (self.pos + 4 > self.buf.len) return null;
        const role = std.enums.fromInt(Role, self.buf[self.pos + 1]) orelse return null;
        const state: State = stateFromByte(self.buf[self.pos + 2]) orelse return null; // a bit this layout lacks ⇒ malformed
        const nl: usize = self.buf[self.pos + 3];
        var p = self.pos + 4;
        if (p + nl > self.buf.len) return null;
        const name = self.buf[p .. p + nl];
        p += nl;
        if (p >= self.buf.len) return null;
        const il: usize = self.buf[p];
        p += 1;
        if (il > ID_MAX) return null; // malformed: no honest producer emits an oversize id
        if (p + il > self.buf.len) return null;
        const id = self.buf[p .. p + il];
        p += il;
        if (p >= self.buf.len) return null;
        const vl: usize = self.buf[p];
        p += 1;
        if (p + vl > self.buf.len) return null;
        const value = self.buf[p .. p + vl];
        p += vl;
        if (p >= self.buf.len) return null;
        const vc: usize = self.buf[p];
        p += 1;
        if (p + vc > self.buf.len or vc > self.verb_scratch.len) return null;
        var vn: usize = 0;
        while (vn < vc) : (vn += 1) {
            self.verb_scratch[vn] = verbFromId(self.buf[p + vn]) orelse return null;
        }
        p += vc;
        if (p >= self.buf.len) return null;
        const tag = std.enums.fromInt(ValueTag, self.buf[p]) orelse return null; // garbage tag ⇒ fail-closed
        p += 1;
        const typed: SemanticValue = switch (tag) {
            .none => .none,
            .date => blk: {
                if (p + 4 > self.buf.len) return null;
                const year = std.mem.readInt(u16, self.buf[p..][0..2], .little);
                const month = std.enums.fromInt(std.time.epoch.Month, self.buf[p + 2]) orelse return null; // month 0 or > 12 ⇒ fail-closed
                const day = self.buf[p + 3];
                p += 4;
                break :blk .{ .date = .{ .year = year, .month = month, .day = day } };
            },
            .index => blk: {
                if (p + 9 > self.buf.len) return null;
                const index = std.mem.readInt(u32, self.buf[p..][0..4], .little);
                const count = std.mem.readInt(u32, self.buf[p + 4 ..][0..4], .little);
                const ll: usize = self.buf[p + 8];
                p += 9;
                if (p + ll > self.buf.len) return null;
                const label = self.buf[p .. p + ll];
                p += ll;
                break :blk .{ .index = .{ .index = index, .count = count, .label = label } };
            },
            .text => blk: {
                if (p >= self.buf.len) return null;
                const tl: usize = self.buf[p];
                p += 1;
                if (p + tl > self.buf.len) return null;
                const t = self.buf[p .. p + tl];
                p += tl;
                break :blk .{ .text = t };
            },
        };
        self.pos = p;
        return .{ .kind = kind, .role = role, .state = state, .name = name, .id = id, .value = value, .verbs = self.verb_scratch[0..vn], .typed = typed };
    }
};

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;
const semanticView = @import("projection.zig").semanticView;
const controls = @import("../controls/controls.zig");
const TextBlock = controls.TextBlock;
const StackPanel = controls.StackPanel;
const Calendar = controls.Calendar;
const Stepper = controls.Stepper;
const Signal = @import("../reactivity/reactivity.zig").Signal;
const Cap = core.Cap;
const Action = core.Action;
const Control = core.Control;

// A small fixture mirroring prismdemo's tree: a Run button (public invoke) plus a SECRET-gated field
// whose mere NAME must never reach a viewer without the cap (the redaction-before-serialize property).
// `kids` is CALLER-OWNED backing for the StackPanel's child slice — it must outlive `form`, so the
// fixture can't allocate an `&.{…}` temporary (it would dangle on return). The caller passes a `[2]`.
fn buildFixture(save: *TextBlock, secret: *TextBlock, kids: *[2]*Control, form: *StackPanel, secret_cap: Cap) void {
    save.* = TextBlock.init("Run");
    save.control.role = .button;
    save.control.name = "Run";
    save.control.id = "run"; // actable ⇒ the authoring gate requires an id
    save.control.actions = &.{.{ .verb = .invoke }}; // PUBLIC action
    secret.* = TextBlock.init("k");
    secret.control.role = .field;
    secret.control.name = "API key"; // the secret name that must be redacted
    secret.control.observe_cap = secret_cap; // unobservable without SECRET; NOT tombstoned ⇒ silence
    kids.* = .{ &save.control, &secret.control };
    form.* = StackPanel.init(kids);
}

test "SemanticWire: an owner/full-cap projection emits the button + its invoke verb structurally" {
    const SECRET: Cap = @fromBackingInt(@intCast(7));
    var save: TextBlock = undefined;
    var secret: TextBlock = undefined;
    var kids: [2]*Control = undefined;
    var form: StackPanel = undefined;
    buildFixture(&save, &secret, &kids, &form, SECRET);

    var sink = SemanticWire{};
    semanticView(&form.control, .{ .caps = .{ .held = &.{SECRET} }, .host_focused = true, .overlay = null }, &sink); // full authority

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
    const SECRET: Cap = @fromBackingInt(@intCast(7));
    var save: TextBlock = undefined;
    var secret: TextBlock = undefined;
    var kids: [2]*Control = undefined;
    var form: StackPanel = undefined;
    buildFixture(&save, &secret, &kids, &form, SECRET);

    var sink = SemanticWire{};
    semanticView(&form.control, .{ .host_focused = true, .overlay = null }, &sink); // PUBLIC-only: holds no caps

    // The structural claim: the secret node was never `open`ed, so no event carries its name…
    for (sink.slice()) |e| {
        try testing.expect(!std.mem.eql(u8, e.name, "API key"));
    }
    // …and therefore its NAME bytes are absent from the serialized stream (omit-before-serialize). This
    // is the load-bearing property for crossing the wire: redaction is structural, not a post-filter.
    var buf: [512]u8 = undefined;
    const n = sink.serialize(&buf);
    try testing.expect(std.mem.find(u8, buf[0..n], "API key") == null);
    // The public button's name + invoke verb DID make it onto the wire.
    try testing.expect(std.mem.find(u8, buf[0..n], "Run") != null);

    // REVERT-PROOF (the omit-before-serialize guard): projecting the SAME tree with the SECRET cap puts
    // "API key" into the stream — so a green redaction test isn't a vacuous "the name was never there."
    var full = SemanticWire{};
    semanticView(&form.control, .{ .caps = .{ .held = &.{SECRET} }, .host_focused = true, .overlay = null }, &full);
    var fbuf: [512]u8 = undefined;
    const fn_ = full.serialize(&fbuf);
    try testing.expect(std.mem.find(u8, fbuf[0..fn_], "API key") != null);
}

test "SemanticWire: an attenuated verb is omitted from the wire (a hidden action can't be replayed)" {
    const ADMIN: Cap = @fromBackingInt(@intCast(9));
    var btn = TextBlock.init("Delete");
    btn.control.role = .button;
    btn.control.name = "Delete";
    btn.control.id = "delete";
    btn.control.actions = &.{.{ .verb = .invoke, .cap = ADMIN }}; // gated action

    var capless = SemanticWire{};
    semanticView(&btn.control, .{ .host_focused = true, .overlay = null }, &capless);
    // The node is observable (PUBLIC) so it appears (open + close = 2 events for a leaf) — but the open
    // carries ZERO verbs (the invoke is attenuated away).
    try testing.expectEqual(@as(usize, 2), capless.n); // open, close
    try testing.expectEqual(EventKind.open, capless.events[0].kind);
    try testing.expectEqual(EventKind.close, capless.events[1].kind);
    try testing.expectEqual(@as(usize, 0), capless.events[0].verbs.len);

    var holder = SemanticWire{};
    semanticView(&btn.control, .{ .caps = .{ .held = &.{ADMIN} }, .host_focused = true, .overlay = null }, &holder);
    try testing.expectEqual(@as(usize, 1), holder.events[0].verbs.len);
    try testing.expectEqual(Verb.invoke, holder.events[0].verbs[0]);
}

test "SemanticWire: a tombstoned redacted node emits a sealed marker (role only, no name)" {
    const SECRET: Cap = @fromBackingInt(@intCast(3));
    var pw = TextBlock.init("k");
    pw.control.role = .field;
    pw.control.name = "password";
    pw.control.observe_cap = SECRET;
    pw.control.tombstone = true; // opted into existence-disclosure

    var sink = SemanticWire{};
    semanticView(&pw.control, .{ .host_focused = true, .overlay = null }, &sink); // capless
    try testing.expectEqual(@as(usize, 1), sink.n);
    try testing.expectEqual(EventKind.tomb, sink.events[0].kind);
    try testing.expectEqual(Role.field, sink.events[0].role);
    // The seal carries no name — the secret stays hidden even while its existence is disclosed.
    var buf: [128]u8 = undefined;
    const n = sink.serialize(&buf);
    try testing.expect(std.mem.find(u8, buf[0..n], "password") == null);
}

test "SemanticWire A4: a node offering every verb discloses them all on the wire" {
    // A node offering EVERY verb (each cap-held) discloses all of them on the wire —
    // discovery never under-reports a verb the invoke path would still enforce.

    const ALLCAP: Cap = @fromBackingInt(@intCast(1));
    var btn = TextBlock.init("All");
    btn.control.role = .button;
    btn.control.name = "All";
    btn.control.id = "all";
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
    semanticView(&btn.control, .{ .caps = .{ .held = &.{ALLCAP} }, .host_focused = true, .overlay = null }, &sink);
    try testing.expect(!sink.overflowed); // every verb fit — no silent clamp
    try testing.expectEqual(@typeInfo(Verb).@"enum".field_names.len, sink.events[0].verbs.len); // ALL verbs disclosed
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
    semanticView(&tb.control, .{ .host_focused = true, .overlay = null }, &sink);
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
    semanticView(&small.control, .{ .host_focused = true, .overlay = null }, &fit);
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
    semanticView(&tb.control, .{ .host_focused = true, .overlay = null }, &sink);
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
    semanticView(&tb2.control, .{ .host_focused = true, .overlay = null }, &fit);
    try testing.expect(!fit.overflowed);
    var fbuf: [NAME_CAP + 64]u8 = undefined;
    const fn2 = fit.serialize(&fbuf);
    try testing.expect((fbuf[0] & SemanticWire.FLAG_TRUNCATED) == 0);
    try testing.expect(!Reader.init(fbuf[0..fn2]).truncated);
}

test "SemanticWire: serialize → Reader round-trips the typed event stream" {
    const SECRET: Cap = @fromBackingInt(@intCast(7));
    var save: TextBlock = undefined;
    var secret: TextBlock = undefined;
    var kids: [2]*Control = undefined;
    var form: StackPanel = undefined;
    buildFixture(&save, &secret, &kids, &form, SECRET);

    var sink = SemanticWire{};
    semanticView(&form.control, .{ .caps = .{ .held = &.{SECRET} }, .host_focused = true, .overlay = null }, &sink);
    var buf: [512]u8 = undefined;
    const n = sink.serialize(&buf);
    try testing.expectEqual(sink.serializedLen(), n); // it fit; len matches

    // Decode it back and assert the button + its verb + its automation id survive the byte trip as
    // typed values (the id is the act-wire address — it MUST round-trip byte-exactly).
    var rd = Reader.init(buf[0..n]);
    var saw_button_invoke = false;
    var count: usize = 0;
    while (rd.next()) |e| {
        count += 1;
        if (e.kind == .open and e.role == .button and std.mem.eql(u8, e.name, "Run")) {
            try testing.expectEqual(@as(usize, 1), e.verbs.len);
            try testing.expectEqual(Verb.invoke, e.verbs[0]);
            try testing.expectEqualStrings("run", e.id);
            saw_button_invoke = true;
        }
    }
    try testing.expectEqual(sink.n, count); // every emitted event decoded
    try testing.expect(saw_button_invoke);
}

test "SemanticWire id gate: an actable node without an id is never advertised as actable" {
    // The authoring gate (Enix's semantic-ui.md §Relocation): an action-bearing node with no id cannot be
    // addressed over the act wire, so disclosing its verbs would advertise an act nobody can request.
    // The sink withholds the verbs (fail-closed) and flags the stream so the defect is visible.
    var btn = TextBlock.init("Run");
    btn.control.role = .button;
    btn.control.name = "Run";
    btn.control.actions = &.{.{ .verb = .invoke }}; // PUBLIC action — but NO id
    var sink = SemanticWire{};
    semanticView(&btn.control, .{ .host_focused = true, .overlay = null }, &sink);
    try testing.expect(sink.bad_id);
    try testing.expectEqual(@as(usize, 0), sink.events[0].verbs.len); // verbs withheld

    var buf: [128]u8 = undefined;
    const n = sink.serialize(&buf);
    try testing.expect((buf[0] & SemanticWire.FLAG_BAD_ID) != 0);
    const rd = Reader.init(buf[0..n]);
    try testing.expect(rd.bad_id); // the reader surfaces the defect

    // REVERT-PROOF: the same node WITH an id keeps its verbs and raises no flag.
    var ok_btn = TextBlock.init("Run");
    ok_btn.control.role = .button;
    ok_btn.control.name = "Run";
    ok_btn.control.id = "run";
    ok_btn.control.actions = &.{.{ .verb = .invoke }};
    var ok_sink = SemanticWire{};
    semanticView(&ok_btn.control, .{ .host_focused = true, .overlay = null }, &ok_sink);
    try testing.expect(!ok_sink.bad_id);
    try testing.expectEqual(@as(usize, 1), ok_sink.events[0].verbs.len);
    var ok_buf: [128]u8 = undefined;
    const ok_n = ok_sink.serialize(&ok_buf);
    try testing.expect((ok_buf[0] & SemanticWire.FLAG_BAD_ID) == 0);
    try testing.expect(!Reader.init(ok_buf[0..ok_n]).bad_id);
}

test "SemanticWire id gate: long names and values never starve a later node's id (ids have their own arena)" {
    // Four TextAreas each carrying a 255-byte value (and a long name) fill the 1 KB name arena; the Button
    // after them still keeps its id and verbs. Values/names may be cut and flagged; the id may not be lost.
    var val: [255]u8 = @splat('v');
    var name: [200]u8 = @splat('n');
    var sink = SemanticWire{};
    for (0..4) |_| {
        sink.open(.field, &name, "", .{}, .empty, false, &val, .none);
        sink.close(.field);
    }
    sink.open(.button, "Delete", "deleteall", .{}, VerbSet.initOne(.invoke), true, "", .none);
    sink.close(.button);
    var found = false;
    for (sink.slice()) |e| {
        if (e.kind == .open and e.role == .button) {
            found = true;
            try testing.expectEqualStrings("deleteall", e.id);
            try testing.expectEqual(@as(usize, 1), e.verbs.len);
        }
    }
    try testing.expect(found);
    try testing.expect(!sink.bad_id);
    try testing.expect(sink.overflowed); // the names/values did overflow the name arena, and said so
}

test "Reader: a state byte with a bit the layout lacks (0xE0) is a malformed record, not a truncated state" {
    var w = SemanticWire{};
    w.open(.button, "b", "", .{ .tree = .{ .selected = true } }, .empty, false, "", .none);
    w.close(.button);
    var buf: [64]u8 = undefined;
    const n = w.serialize(&buf);
    try testing.expect(streamWellFormed(buf[0..n]));
    // Byte layout: [flags][version] then [kind][role][state]…
    buf[4] |= 0xE0;
    var rd = Reader.init(buf[0..n]);
    try testing.expect(rd.next() == null);
    try testing.expect(!streamWellFormed(buf[0..n]));
    try testing.expect(stateFromByte(0xE0) == null);
    try testing.expect(stateFromByte(0x40) == null); // an expanded value with no disclosure flag
    for ([_]?bool{ null, false, true }) |x| {
        const st = State{ .tree = .{ .selected = true, .expanded = x } };
        try testing.expectEqual(x, stateFromByte(stateByte(st)).?.tree.expanded);
    }
    try testing.expectEqual(@as(u8, 0), stateByte(.{})); // not a disclosure: byte unchanged from version 2
    try testing.expect(stateFromByte(stateByte(.{ .focused = true, .tree = .{ .hovered = true } })) != null);
}

test "SemanticWire id gate: an oversize id is dropped whole (never truncated) and flagged" {
    // Truncating an id could collide it with a sibling's — so an over-ID_MAX id is dropped entirely.
    // On an actable node that also withholds the verbs (unaddressable ⇒ not advertised).
    var big_id: [ID_MAX + 1]u8 = undefined;
    @memset(&big_id, 'q');
    var btn = TextBlock.init("Run");
    btn.control.role = .button;
    btn.control.name = "Run";
    btn.control.id = &big_id;
    btn.control.actions = &.{.{ .verb = .invoke }};
    var sink = SemanticWire{};
    semanticView(&btn.control, .{ .host_focused = true, .overlay = null }, &sink);
    try testing.expect(sink.bad_id);
    try testing.expectEqual(@as(usize, 0), sink.events[0].id.len); // dropped, not clipped
    try testing.expectEqual(@as(usize, 0), sink.events[0].verbs.len);

    // A malformed stream CLAIMING an oversize id fails decode outright (fail-closed hostile bytes):
    // header + one event whose id_len says ID_MAX+1.
    var crafted: [16]u8 = @splat(0);
    crafted[0] = 0; // flags
    crafted[1] = SemanticWire.VERSION_BYTE; // a CURRENT stream — so the id bound, not the version, is what fails
    crafted[2] = @backingInt(EventKind.open);
    crafted[3] = @backingInt(Role.button);
    crafted[4] = 0; // state
    crafted[5] = 0; // name_len
    crafted[6] = ID_MAX + 1; // id_len over the bound ⇒ malformed
    var rd = Reader.init(&crafted);
    try testing.expect(!rd.bad_version);
    try testing.expect(rd.next() == null);
    // Positive twin: the same record with a legal id_len (0) decodes, proving the None above was the id.
    crafted[6] = 0;
    var ok_rd = Reader.init(&crafted);
    try testing.expect(ok_rd.next() != null);
}

test "SemanticWire version byte: a reader FAILS CLOSED on any layout it doesn't know -- older, newer, or no version at all" {
    var b = TextBlock.init("Run");
    b.control.role = .button;
    b.control.name = "Run";
    var sink = SemanticWire{};
    semanticView(&b.control, .{ .host_focused = true, .overlay = null }, &sink);
    var buf: [64]u8 = undefined;
    const n = sink.serialize(&buf);
    try testing.expectEqual(SemanticWire.VERSION_BYTE, buf[1]);
    var good = Reader.init(buf[0..n]);
    while (good.next()) |_| {}
    try testing.expectEqual(n, good.pos); // the current layout decodes whole

    // A NEWER producer (next version byte) — rejected wholesale, and a full-decode check fails.
    buf[1] = 0x80 | (SemanticWire.WIRE_VERSION + 1);
    var newer = Reader.init(buf[0..n]);
    try testing.expect(newer.bad_version);
    try testing.expect(newer.next() == null);
    try testing.expect(newer.pos != n);

    // A stream in the layout BEFORE the version byte existed ([flags][events…]) — rejected, not misparsed.
    var old_shape: [64]u8 = undefined;
    old_shape[0] = buf[0];
    @memcpy(old_shape[1 .. n - 1], buf[2..n]);
    var older = Reader.init(old_shape[0 .. n - 1]);
    try testing.expect(older.bad_version);
    try testing.expect(older.next() == null);

    // …and a reader that PREDATES the version byte reads byte 1 as an event kind: no EventKind has the
    // high bit, so its very first decode fails closed on a current stream.
    inline for (@typeInfo(EventKind).@"enum".field_values) |fv| comptime std.debug.assert(fv & 0x80 == 0);
    try testing.expect(std.enums.fromInt(EventKind, SemanticWire.VERSION_BYTE) == null);
}

test "streamIdsUnique: duplicate open-event ids reject the stream; distinct ids pass" {
    var a = TextBlock.init("A");
    a.control.role = .button;
    a.control.name = "A";
    a.control.id = "go";
    a.control.actions = &.{.{ .verb = .invoke }};
    var b = TextBlock.init("B");
    b.control.role = .button;
    b.control.name = "B";
    b.control.id = "go"; // DUPLICATE of a's id
    b.control.actions = &.{.{ .verb = .invoke }};
    var panel = StackPanel.init(&.{ &a.control, &b.control });
    var sink = SemanticWire{};
    semanticView(&panel.control, .{ .host_focused = true, .overlay = null }, &sink);
    var buf: [256]u8 = undefined;
    const n = sink.serialize(&buf);
    try testing.expect(!streamIdsUnique(buf[0..n])); // ambiguity ⇒ reject wholesale

    // REVERT-PROOF: distinct ids validate (and id-less non-actable nodes don't count as duplicates).
    b.control.id = "stop";
    var sink2 = SemanticWire{};
    semanticView(&panel.control, .{ .host_focused = true, .overlay = null }, &sink2);
    var buf2: [256]u8 = undefined;
    const n2 = sink2.serialize(&buf2);
    try testing.expect(streamIdsUnique(buf2[0..n2]));
}

// ── typed semantic VALUE (01M28M28Q): Calendar/Stepper publish a typed property, wire round-trip ────

test "SemanticWire: Calendar's typed value (a date) round-trips through serialize→Reader" {
    var cal = try Calendar.init(2026, 9);
    cal.setDay(11);
    var sink = SemanticWire{};
    semanticView(&cal.control, .{ .host_focused = true, .overlay = null }, &sink);
    try testing.expectEqual(SemanticValue{ .date = .{ .year = 2026, .month = .sep, .day = 11 } }, sink.events[0].typed);

    var buf: [128]u8 = undefined;
    const n = sink.serialize(&buf);
    var rd = Reader.init(buf[0..n]);
    const e = rd.next() orelse return error.EventMissing;
    try testing.expectEqual(EventKind.open, e.kind);
    switch (e.typed) {
        .date => |d| {
            try testing.expectEqual(@as(u16, 2026), d.year);
            try testing.expectEqual(std.time.epoch.Month.sep, d.month);
            try testing.expectEqual(@as(u8, 11), d.day);
        },
        else => return error.WrongTypedVariant,
    }

    // REVERT-PROOF: no selection (day 0) ⇒ `.none`, not a degenerate date — a wire consumer never has
    // to know Calendar's own "0 = no selection" sentinel.
    cal.setDay(0);
    var sink2 = SemanticWire{};
    semanticView(&cal.control, .{ .host_focused = true, .overlay = null }, &sink2);
    try testing.expectEqual(SemanticValue.none, sink2.events[0].typed);
}

test "SemanticWire: Stepper's typed value (an index) round-trips through serialize→Reader" {
    var st = Stepper.init(5, 0);
    st.setCurrent(3);
    var sink = SemanticWire{};
    semanticView(&st.control, .{ .host_focused = true, .overlay = null }, &sink);
    // expectEqualDeep, not expectEqual: `.index.label` is a slice, and `expectEqual`'s slice arm compares
    // POINTER IDENTITY (std/testing.zig), which would spuriously fail two independently-sourced empty
    // slices of equal content.
    try testing.expectEqualDeep(SemanticValue{ .index = .{ .index = 3, .count = 5, .label = "" } }, sink.events[0].typed);

    var buf: [128]u8 = undefined;
    const n = sink.serialize(&buf);
    var rd = Reader.init(buf[0..n]);
    const e = rd.next() orelse return error.EventMissing;
    switch (e.typed) {
        .index => |ix| {
            try testing.expectEqual(@as(u32, 3), ix.index);
            try testing.expectEqual(@as(u32, 5), ix.count);
            try testing.expectEqualStrings("", ix.label);
        },
        else => return error.WrongTypedVariant,
    }
}

test "SemanticWire: the typed value is read LIVE — a signal set is visible with NO render pass in between" {
    // The change-notification requirement (01M28M28Q): `semanticValue` reads the control's CURRENT
    // state on every call (never a cached copy synced at render), so a `sig.set(...)`/`setDay`/
    // `setCurrent` reaches the very next projection with no `measure`/`arrange`/`render` call at all —
    // unlike List's `sem_state.selected`, which needed an explicit render-time sync because it IS a
    // stored, potentially-stale copy. This test never calls measure/arrange/render on either control.
    var day_sig = Signal(u8).init(5);
    var cal = try Calendar.init(2026, 9);
    try cal.bindDay(&day_sig);
    day_sig.set(20); // change site: a signal write, not a render
    var csink = SemanticWire{};
    semanticView(&cal.control, .{ .host_focused = true, .overlay = null }, &csink);
    switch (csink.events[0].typed) {
        .date => |d| try testing.expectEqual(@as(u8, 20), d.day),
        else => return error.WrongTypedVariant,
    }

    var step_sig = Signal(usize).init(0);
    var st = Stepper.init(5, 0);
    try st.bindStep(&step_sig);
    step_sig.set(4); // change site: a signal write, not a render
    var ssink = SemanticWire{};
    semanticView(&st.control, .{ .host_focused = true, .overlay = null }, &ssink);
    switch (ssink.events[0].typed) {
        .index => |ix| try testing.expectEqual(@as(u32, 4), ix.index),
        else => return error.WrongTypedVariant,
    }
}

test "SemanticWire: a control with no semanticValue vtable fn is UNAFFECTED — typed is .none, every other field unchanged (old-reader compat)" {
    // The compat obligation this task named ("an old reader seeing a new tag must not misparse"):
    // `typed` is a NEW SIBLING field on `Event`, not a reuse of `value` with a lifted `.edit`
    // restriction — so a control that never opts in (the vast majority; TextBlock has no
    // `semanticValue`) round-trips byte-for-byte identically to before this change in every field it
    // already had, and a reader that never reads `.typed` (SemanticText/A11yReader's callers that only
    // format `value`/`name`) sees no behavior change at all.
    var tb = TextBlock.init("hello");
    tb.control.role = .label;
    tb.control.name = "hello";
    var sink = SemanticWire{};
    semanticView(&tb.control, .{ .host_focused = true, .overlay = null }, &sink);
    try testing.expectEqual(SemanticValue.none, sink.events[0].typed);
    try testing.expectEqualStrings("hello", sink.events[0].name);
    try testing.expectEqualStrings("", sink.events[0].value); // unaffected: TextBlock has no .edit widget

    var buf: [128]u8 = undefined;
    const n = sink.serialize(&buf);
    var rd = Reader.init(buf[0..n]);
    const e = rd.next() orelse return error.EventMissing;
    try testing.expectEqual(SemanticValue.none, e.typed);
    try testing.expectEqualStrings("hello", e.name);
}

// ── streamWellFormed (01M28SJNJ): the consumer-side structural check ────────────────────────────────

// A lone actable button, serialized for real: [flags][version] open{button,"Run","run",[invoke]} close{button}.
// The base every hostile variant below is derived from, so each rejection rests on the ONE mutation.
fn leafButtonStream(buf: []u8) usize {
    var btn = TextBlock.init("Run");
    btn.control.role = .button;
    btn.control.name = "Run";
    btn.control.id = "run";
    btn.control.actions = &.{.{ .verb = .invoke }};
    var sink = SemanticWire{};
    semanticView(&btn.control, .{ .host_focused = true, .overlay = null }, &sink);
    return sink.serialize(buf);
}
const HDR = 2; // [flags][version]
const LEAF_OPEN_LEN = 15; // kind,role,state,name_len,"Run",id_len,"run",value_len,verb_count,invoke,value_tag
const LEAF_CLOSE_LEN = 8; // kind,role,state,name_len,id_len,value_len,verb_count,value_tag

test "streamWellFormed: every stream an honest producer emits is accepted" {
    const SECRET: Cap = @fromBackingInt(@intCast(7));
    var save: TextBlock = undefined;
    var secret: TextBlock = undefined;
    var kids: [2]*Control = undefined;
    var form: StackPanel = undefined;
    buildFixture(&save, &secret, &kids, &form, SECRET);
    var buf: [512]u8 = undefined;
    // Both classes of a nested tree (the redacted one omits a subtree — still balanced).
    var full = SemanticWire{};
    semanticView(&form.control, .{ .caps = .{ .held = &.{SECRET} }, .host_focused = true, .overlay = null }, &full);
    try testing.expect(streamWellFormed(buf[0..full.serialize(&buf)]));
    var public = SemanticWire{};
    semanticView(&form.control, .{ .host_focused = true, .overlay = null }, &public);
    try testing.expect(streamWellFormed(buf[0..public.serialize(&buf)]));
    // A tombstone (no close of its own), a typed value, and an EMPTY projection (header bytes only).
    var pw = TextBlock.init("k");
    pw.control.role = .field;
    pw.control.observe_cap = SECRET;
    pw.control.tombstone = true;
    var tomb_sink = SemanticWire{};
    semanticView(&pw.control, .{ .host_focused = true, .overlay = null }, &tomb_sink);
    try testing.expect(streamWellFormed(buf[0..tomb_sink.serialize(&buf)]));
    var cal = try Calendar.init(2026, 9);
    cal.setDay(11);
    var cal_sink = SemanticWire{};
    semanticView(&cal.control, .{ .host_focused = true, .overlay = null }, &cal_sink);
    try testing.expect(streamWellFormed(buf[0..cal_sink.serialize(&buf)]));
    pw.control.tombstone = false; // unobservable + untombstoned ⇒ the projection is silence
    var none_sink = SemanticWire{};
    semanticView(&pw.control, .{ .host_focused = true, .overlay = null }, &none_sink);
    const nn = none_sink.serialize(&buf);
    try testing.expectEqual(@as(usize, HDR), nn); // header only: flags + version
    try testing.expect(streamWellFormed(buf[0..nn]));
    try testing.expect(streamWellFormed(""));
}

test "streamWellFormed: an event-count-clamped tree is a FLAGGED prefix — accepted only because of FLAG_TRUNCATED" {
    // 40 children ⇒ 1 + 40×2 + 1 = 82 events > MAX_EVENTS: the sink drops the SUFFIX (incl. the root's
    // close), so the honest stream ends inside the root. The header flag is the only thing that admits it.
    var leaves: [40]TextBlock = undefined;
    var kids: [40]*Control = undefined;
    for (&leaves, &kids) |*l, *k| {
        l.* = TextBlock.init("x");
        l.control.role = .label;
        l.control.name = "x";
        k.* = &l.control;
    }
    var panel = StackPanel.init(&kids);
    var sink = SemanticWire{};
    semanticView(&panel.control, .{ .host_focused = true, .overlay = null }, &sink);
    try testing.expect(sink.overflowed);
    var buf: [2048]u8 = undefined;
    const n = sink.serialize(&buf);
    try testing.expect((buf[0] & SemanticWire.FLAG_TRUNCATED) != 0);
    try testing.expect(streamWellFormed(buf[0..n]));
    // PAIRED NEGATIVE: the identical bytes with the flag cleared — an unflagged stream ending inside a
    // node is something no honest producer emits.
    buf[0] &= ~SemanticWire.FLAG_TRUNCATED;
    try testing.expect(!streamWellFormed(buf[0..n]));
}

test "streamWellFormed: an unclosed open, a stray close, a role-mismatched close, a payload-bearing close, trailing bytes — each refused" {
    var base: [64]u8 = undefined;
    const n = leafButtonStream(&base);
    try testing.expectEqual(@as(usize, HDR + LEAF_OPEN_LEN + LEAF_CLOSE_LEN), n);
    try testing.expect(streamWellFormed(base[0..n])); // the unmutated base is accepted

    // (1) the close dropped: decodes cleanly to the end, but the button is never closed.
    const unclosed = base[0 .. HDR + LEAF_OPEN_LEN];
    var rd = Reader.init(unclosed);
    while (rd.next()) |_| {}
    try testing.expectEqual(unclosed.len, rd.pos); // byte-level decoding alone ACCEPTS it
    try testing.expect(!streamWellFormed(unclosed));
    var flagged: [64]u8 = undefined; // …and the same bytes WITH the truncation flag are an honest prefix
    @memcpy(flagged[0..unclosed.len], unclosed);
    flagged[0] = SemanticWire.FLAG_TRUNCATED;
    try testing.expect(streamWellFormed(flagged[0..unclosed.len]));

    // (2) a close with nothing open: [flags][version][close].
    var stray: [HDR + LEAF_CLOSE_LEN]u8 = undefined;
    @memcpy(stray[0..HDR], base[0..HDR]);
    @memcpy(stray[HDR..], base[HDR + LEAF_OPEN_LEN .. n]);
    try testing.expect(!streamWellFormed(&stray));

    // (3) the close names ANOTHER node's role.
    var mism: [64]u8 = undefined;
    @memcpy(mism[0..n], base[0..n]);
    mism[HDR + LEAF_OPEN_LEN + 1] = @backingInt(Role.field);
    try testing.expect(!streamWellFormed(mism[0..n]));

    // (4) a close carrying a name (tomb/close record only a role).
    var named: [64]u8 = undefined;
    @memcpy(named[0 .. HDR + LEAF_OPEN_LEN], base[0 .. HDR + LEAF_OPEN_LEN]);
    const close_named = [_]u8{ @backingInt(EventKind.close), @backingInt(Role.button), 0, 1, 'x', 0, 0, 0, 0 };
    @memcpy(named[HDR + LEAF_OPEN_LEN ..][0..close_named.len], &close_named);
    const nn = HDR + LEAF_OPEN_LEN + close_named.len;
    try testing.expect(!streamWellFormed(named[0..nn]));

    // (5) one trailing byte past a complete stream.
    var trail: [64]u8 = undefined;
    @memcpy(trail[0..n], base[0..n]);
    trail[n] = @backingInt(EventKind.open);
    try testing.expect(!streamWellFormed(trail[0 .. n + 1]));
}

test "streamWellFormed: a stream one wire-shape BEHIND is refused, not misparsed" {
    // The SAME lone "Run" button in every past layout. None carries the version byte, so each is refused
    // at byte 1 (`bad_version`) before a single event decodes.
    // pre-value: [id…][verb_count][verb…], no value, no value_tag.
    const pre_value = [_]u8{ 0, 1, 3, 0, 3, 'R', 'u', 'n', 3, 'r', 'u', 'n', 1, 0, 3, 3, 0, 0, 0 };
    // pre-typed: the value field but no value_tag.
    const pre_typed = [_]u8{ 0, 1, 3, 0, 3, 'R', 'u', 'n', 3, 'r', 'u', 'n', 0, 1, 0, 3, 3, 0, 0, 0, 0, 0 };
    // pre-version: today's per-event layout with no version byte in the header.
    const pre_version = [_]u8{ 0, 1, 3, 0, 3, 'R', 'u', 'n', 3, 'r', 'u', 'n', 0, 1, 0, 0, 3, 3, 0, 0, 0, 0, 0, 0 };
    // v1: today's per-event layout under the version-1 byte — the shape before the `layer` record
    // (01M28TCAF). A v1 reader must never meet a layer it would misread; a v2 reader refuses v1 bytes.
    const v1 = [_]u8{ 0, 0x80 | 1 } ++ pre_version[1..].*;
    for ([_][]const u8{ &pre_value, &pre_typed, &pre_version, &v1 }) |old| {
        var rd = Reader.init(old);
        try testing.expect(rd.bad_version);
        try testing.expect(rd.next() == null);
        try testing.expect(!streamWellFormed(old));
    }
    // The structural check stays load-bearing BEHIND the version byte: pre-value events under a current
    // version byte decode as ONE open with three verbs (the old verb_count read as value_len, the close
    // record's bytes as verbs) that consumes the buffer exactly — only the nesting check refuses it.
    const spoofed = [_]u8{ 0, SemanticWire.VERSION_BYTE } ++ pre_value[1..].*;
    var rd = Reader.init(&spoofed);
    var count: usize = 0;
    while (rd.next()) |e| {
        count += 1;
        try testing.expectEqual(@as(usize, 3), e.verbs.len); // the misparse, pinned so the premise can't rot
    }
    try testing.expectEqual(@as(usize, 1), count);
    try testing.expectEqual(spoofed.len, rd.pos); // decoding alone accepts it…
    try testing.expect(!streamWellFormed(&spoofed)); // …the structural check refuses it
    // PAIRED POSITIVE: the same button in the CURRENT layout is exactly what serialize emits, and accepted.
    const current = [_]u8{ 0, SemanticWire.VERSION_BYTE } ++ pre_version[1..].*;
    var real: [64]u8 = undefined;
    try testing.expectEqualSlices(u8, &current, real[0..leafButtonStream(&real)]);
    try testing.expect(streamWellFormed(&current));
}

test "streamWellFormed: the forest grammar — a layer only at the top level, after an OPENED root, each with exactly one subtree, one key owner" {
    var leaf: [64]u8 = undefined;
    const ln = leafButtonStream(&leaf);
    const hdr = leaf[0..HDR];
    const ev = leaf[HDR..ln]; // one whole subtree: the Run button's open + close
    const open_only = leaf[HDR .. HDR + LEAF_OPEN_LEN];
    const close_only = leaf[HDR + LEAF_OPEN_LEN .. ln];
    const LK = [_]u8{ @backingInt(EventKind.layer), SemanticWire.LAYER_KEYS };
    const L = [_]u8{ @backingInt(EventKind.layer), 0 };
    const tomb = [_]u8{ @backingInt(EventKind.tomb), @backingInt(Role.field), 0, 0, 0, 0, 0, 0 };
    const Case = struct { parts: []const []const u8, ok: bool, why: []const u8 };
    const cases = [_]Case{
        .{ .parts = &.{ hdr, ev, &LK, ev }, .ok = true, .why = "base + one keys layer" },
        .{ .parts = &.{ hdr, ev, &L, ev, &LK, ev }, .ok = true, .why = "two layers, the top one the key owner" },
        .{ .parts = &.{ hdr, ev, &L, &tomb }, .ok = true, .why = "a sealed (tombstoned) entry" },
        .{ .parts = &.{ hdr, open_only, &L, ev, close_only }, .ok = false, .why = "a layer inside a node" },
        .{ .parts = &.{ hdr, ev, &L }, .ok = false, .why = "a marker with no subtree" },
        .{ .parts = &.{ hdr, ev, &LK, ev, &LK, ev }, .ok = false, .why = "two key owners" },
        .{ .parts = &.{ hdr, ev, ev }, .ok = false, .why = "a second root with no layer before it" },
        .{ .parts = &.{ hdr, &tomb, &L, ev }, .ok = false, .why = "a layer after a sealed base" },
        .{ .parts = &.{ hdr, &L, ev }, .ok = false, .why = "a layer before any root" },
        .{ .parts = &.{ hdr, ev, &L, &L, ev }, .ok = false, .why = "a layer directly after a layer" },
        .{ .parts = &.{ hdr, ev, &[_]u8{ @backingInt(EventKind.layer), 0x02 }, ev }, .ok = false, .why = "an undefined layer flag" },
        .{ .parts = &.{ hdr, ev, &[_]u8{@backingInt(EventKind.layer)} }, .ok = false, .why = "a cut-off layer record" },
    };
    for (cases) |c| {
        var buf: [256]u8 = undefined;
        var n: usize = 0;
        for (c.parts) |p| {
            @memcpy(buf[n..][0..p.len], p);
            n += p.len;
        }
        if (streamWellFormed(buf[0..n]) != c.ok) {
            std.debug.print("streamWellFormed mis-judged: {s}\n", .{c.why});
            return error.TestUnexpectedResult;
        }
    }
    // An honest producer clamped at MAX_EVENTS can stop right after a marker: admitted only under the flag.
    var cut: [64]u8 = undefined;
    var cn: usize = 0;
    for ([_][]const u8{ hdr, ev, &LK }) |p| {
        @memcpy(cut[cn..][0..p.len], p);
        cn += p.len;
    }
    cut[0] = SemanticWire.FLAG_TRUNCATED;
    try testing.expect(streamWellFormed(cut[0..cn]));
}

test "SemanticWire: a layer record round-trips serialize → Reader and is sized by serializedLen" {
    var w = SemanticWire{};
    w.open(.list, "menu", "", .{}, .empty, false, "", .none);
    w.close(.list);
    w.layer(true);
    w.open(.menuitem, "Cut", "", .{ .tree = .{ .selected = true }, .focused = true }, .empty, false, "", .none);
    w.close(.menuitem);
    var buf: [128]u8 = undefined;
    const n = w.serialize(&buf);
    try testing.expectEqual(w.serializedLen(), n);
    try testing.expect(streamWellFormed(buf[0..n]));
    var rd = Reader.init(buf[0..n]);
    _ = rd.next(); // open list
    _ = rd.next(); // close list
    const l = rd.next().?;
    try testing.expectEqual(EventKind.layer, l.kind);
    try testing.expect(l.keys);
    const cut = rd.next().?;
    try testing.expectEqualStrings("Cut", cut.name);
    try testing.expect(cut.state.tree.selected and cut.state.focused);
    _ = rd.next();
    try testing.expect(rd.next() == null);
    try testing.expectEqual(n, rd.pos);
}

test "a TextArea's 4 KB value is cut to the wire's length field, flagged, and starves no later node (b8 L1)" {
    var ta = controls.TextArea.init();
    ta.control.role = .field;
    ta.control.name = "Log";
    var big: [4000]u8 = @splat('x');
    big[VALUE_MAX - 1] = 0xC3; // a two-byte scalar straddling the cut: dropped whole, not split
    big[VALUE_MAX] = 0xA9;
    try ta.setText(&big);
    var btn = controls.Button.init("Go", &.{.{ .verb = .invoke }});
    btn.control.id = "go";
    var form = controls.StackPanel.init(&.{ &ta.control, &btn.control });
    var sink = SemanticWire{};
    semanticView(&form.control, .{ .host_focused = true, .overlay = null }, &sink);
    var found = false;
    var goes = false;
    for (sink.events[0..sink.n]) |e| {
        if (std.mem.eql(u8, e.name, "Log")) {
            try testing.expectEqual(VALUE_MAX - 1, e.value.len);
            found = true;
        }
        if (std.mem.eql(u8, e.name, "Go")) {
            try testing.expectEqualStrings("Go", e.name);
            try testing.expectEqualStrings("go", e.id);
            try testing.expectEqual(@as(usize, 1), e.verbs.len);
            goes = true;
        }
    }
    try testing.expect(found);
    try testing.expect(goes);
    try testing.expect(!sink.bad_id);
    try testing.expect(sink.overflowed); // the cut is surfaced
    var buf: [1200]u8 = undefined;
    const n = sink.serialize(&buf);
    try testing.expect((buf[0] & SemanticWire.FLAG_TRUNCATED) != 0);
    try testing.expect(n < 700);
}

test "SemanticWire: a disclosure's expanded state survives serialize and Reader" {
    var tb = TextBlock.init("src");
    tb.control.role = .listitem;
    tb.control.sem_state.expanded = true;
    var sink = SemanticWire{};
    semanticView(&tb.control, .{ .host_focused = true, .overlay = null }, &sink);
    var buf: [128]u8 = undefined;
    const n = sink.serialize(&buf);
    var rd = Reader.init(buf[0..n]);
    const e = rd.next().?;
    try testing.expectEqual(@as(?bool, true), e.state.tree.expanded);
}
