//! `SemanticMirror` — the projection sink behind the browser host's accessibility mirror
//! (accessibility-web.md item 1). A fourth sink on `semanticView`, and unlike `SemanticWire` it is
//! allocator-backed and unbounded: no event cap, no name budget, no automation-id gate (that rule protects
//! a cross-process address; the mirror's address is the node's own `key`). Per node it records the key (the
//! control's address, compared and never dereferenced, valid for one generation), the role, the
//! `WidgetKind`, the state without `hovered`, flags, the shown rect in surface pixels, the cap-attenuated
//! verbs, the name, the live value, the typed value and the normalized numeric value.
//!
//! The sink learns a node's pointer through `at`, which `semanticView` calls before each `open` and `tomb`
//! on a sink that declares it; every other fact it takes from the sink's own arguments, so the stream shows
//! exactly what the walk emits.
//!
//! The stream is little-endian. A 16-byte header, then the body whose bytes `hash` covers (the generation
//! is the one thing the header carries that the body does not, so a rebuilt-identical stream hashes equal):
//!
//!   header: u32 version, u32 generation, u32 body_len, u32 node_count
//!   open:   u8 1, u64 key, u8 role, u8 kind (`kind_codes`; 255 none, 0 other), u8 state, u8 flags, u64 group, u16 group_pos, u16 group_size, u8 mnemonic, u8 verbs, u8 num_kind,
//!           u8 typed_tag, u32 x, y, w, h, f32 num, f32 min, f32 max, f32 step, str name, str value, typed payload
//!   tomb:   u8 2, u64 key, u8 role, u32 x, y, w, h
//!   close:  u8 3
//!   layer:  u8 4, u8 keys
//!   str:    u32 len, bytes;  typed payload: date u16 year, u8 month, u8 day | index u32 index, u32 count,
//!           str label | text str
//!   state bits: 0 focused, 1 disabled, 2 checked, 3 selected, 4 expanded is known (a disclosure), 5 expanded. flags: 0 ring member, 1 accepts text, 2 horizontal
//!   (a scroll bar's axis; a vertical bar and every other node leave it clear), 3 Tab stop (a ring member the ring's Tab stops on:
//!   `FocusRing.isTabStop`), 4 radio group host (`FocusRing.groupHost`: the named container that is a radio group's `radiogroup`).
//!   `group` is the key of the "one Tab stop, arrows inside" group a ring member belongs to
//!   (`FocusRing.groupKey`: a radio group's shared signal, a ToolBar's own address), 0 for none; on a host node it is the key of the
//!   group the host stands for.
//!
//!   version 2 added flag bit 2. A reader fails closed on a version it does not know, so a page built for
//!   version 1 reads nothing from a version 2 stream rather than a vertical bar's arrows as horizontal ones.
//!   version 3 replaced has_num with `num_kind` (0 none; 1 a fraction, `num` in 0..1: scroll bar, progress bar; 2 ranged,
//!   `num` in the control's units: Slider, NumericUpDown) and added `min`, `max`, `step` after `num`, zero unless ranged.
//!   version 4 added the state bits 4 and 5: a disclosure (a TreeView branch row) carries `expanded` (bit 4 set, bit 5 the value);
//!   a node that is not one leaves both clear.
//!   version 5 added flag bit 3 (Tab stop), the `group` u64 after `flags`, and kind code 22 (toolbar), so a page can
//!   emit `role=radiogroup` / `role=toolbar` and a roving tabindex.
//!   version 6 added flag bit 4 (radio group host) and `group_pos`, `group_size` after `group`: a radio's 1-based position among
//!   the ring members sharing its group key (ring order, a disabled member counts) and the size of that set, 0, 0 for a node that
//!   is no radio. The page emits `role=radiogroup` for a host only; a group with no host gets no group element, its radios carry
//!   `aria-posinset` / `aria-setsize`. A v5 stream reads as nothing.
//!   version 7 added `mnemonic` after `group_size`: the ASCII-lowercase access key (`Control.mnemonicChar`) of a control whose access key
//!   activates it (`on_mnemonic == .activate`), when `mnemonic_cues` is on; 0 otherwise. The page sets `aria-keyshortcuts="Alt+S"`.
//!   A v6 stream reads as nothing.
//!   version 8 added kind codes 23 (calendar), 24 (datepicker), 25 (timepicker) and 26 (separator): the controls a target may draw itself
//!   or realize natively. A v7 stream reads as nothing.
//!   verbs: bit i is `Verb` ordinal i (a byte: `Verb` may not outgrow 8 members without a version bump — checked
//!   at compile time below). A rect of zero width or height is empty (clipped or unarranged).

const std = @import("std");
const core = @import("../core/core.zig");
const Control = core.Control;
const Role = core.Role;
const State = core.State;
const VerbSet = core.VerbSet;
const SemanticValue = core.SemanticValue;
const WidgetKind = core.WidgetKind;
const Verb = core.Verb;
const FocusRing = @import("../input/focus.zig").FocusRing;

pub const version: u32 = 8;

// The verb field is one byte, bit i = `Verb` ordinal i. A ninth verb would shift past it: widen the field
// and bump `version` first.
comptime {
    if (@typeInfo(Verb).@"enum".field_names.len > 8)
        @compileError("mirror_sink: the verbs byte holds 8 verbs; widen the field and bump `version` before adding a ninth Verb");
}
pub const header_len = 16;
pub const no_kind: u8 = 255;
pub const num_none: u8 = 0;
pub const num_fraction: u8 = 1;
pub const num_ranged: u8 = 2;

fn finite(f: f32) f32 {
    return if (std.math.isFinite(f)) f else 0;
}

/// The wire's code for each `WidgetKind` a page maps to a DOM role; every other kind with a descriptor
/// is `kind_other`. Fixed here so the page's table does not depend on the enum's declaration order.
pub const kind_other: u8 = 0;
const kind_codes = [_]struct { WidgetKind, u8 }{
    .{ .label, 1 },          .{ .button, 2 },     .{ .checkbox, 3 },      .{ .edit, 4 },             .{ .progress, 5 },
    .{ .radio, 6 },          .{ .combo, 7 },      .{ .slider, 8 },        .{ .group, 9 },            .{ .tab, 10 },
    .{ .listbox, 11 },       .{ .statusbar, 12 }, .{ .tree, 13 },         .{ .table, 14 },           .{ .scrollbar, 15 },
    .{ .numericupdown, 16 }, .{ .textarea, 17 },  .{ .context_menu, 18 }, .{ .completion_list, 19 }, .{ .tooltip, 20 },
    .{ .scrollviewer, 21 },  .{ .toolbar, 22 },   .{ .calendar, 23 },     .{ .datepicker, 24 },      .{ .timepicker, 25 },
    .{ .separator, 26 },
};

pub fn kindCode(k: WidgetKind) u8 {
    inline for (kind_codes) |e| if (e[0] == k) return e[1];
    return kind_other;
}

/// The kind a wire code names; null for `kind_other` and for a code nothing assigns.
pub fn kindFromCode(c: u8) ?WidgetKind {
    inline for (kind_codes) |e| if (e[1] == c) return e[0];
    return null;
}

pub const Tag = enum(u8) { open = 1, tomb = 2, close = 3, layer = 4 };
pub const state_focused: u8 = 1;
pub const state_disabled: u8 = 2;
pub const state_checked: u8 = 4;
pub const state_selected: u8 = 8;
pub const state_expandable: u8 = 16;
pub const state_expanded: u8 = 32;
pub const flag_ring: u8 = 1;
pub const flag_text: u8 = 2;
pub const flag_horizontal: u8 = 4;
pub const flag_stop: u8 = 8;
pub const flag_group_host: u8 = 16;

pub const SemanticMirror = struct {
    alloc: std.mem.Allocator,
    bytes: std.ArrayList(u8) = .empty,
    /// The focus ring's members (`FocusRing.items`): a node in it is flagged focusable.
    ring: []const *Control = &.{},
    /// What a control's cell rect is multiplied by to reach surface pixels (1, 1 in the native look).
    cell_w: u32 = 1,
    cell_h: u32 = 1,
    nodes: u32 = 0,
    /// An allocation failed while building: the stream is not whole and must not be used.
    failed: bool = false,
    cur: ?*const Control = null,
    /// Emit the `mnemonic` byte (the host's cue switch: off where the access key cannot be pressed, macOS).
    mnemonic_cues: bool = true,
    /// The radio groups' hosts of this build (`FocusRing.groupHost`), resolved once in `begin` from `ring`.
    hosts: std.ArrayList(Host) = .empty,

    const Host = struct { node: *const Control, key: u64 };

    pub fn init(alloc: std.mem.Allocator) SemanticMirror {
        return .{ .alloc = alloc };
    }

    pub fn deinit(self: *SemanticMirror) void {
        self.bytes.deinit(self.alloc);
        self.hosts.deinit(self.alloc);
    }

    /// Proof a stream is being built: `begin` hands one out, `finish` consumes it, so a `finish` without a
    /// `begin` has no token to pass. Build a stream by walking the mirror as the sink in between.
    pub const Building = struct { mirror: *const SemanticMirror };
    /// Proof a stream is sealed: `finish` hands one out (null when the build failed), `setGeneration` takes
    /// it, so a re-stamp of an unsealed (empty) buffer has no token to pass.
    pub const Sealed = struct { mirror: *const SemanticMirror };

    /// Start a fresh stream (the buffer's capacity is kept).
    pub fn begin(self: *SemanticMirror) Building {
        self.bytes.clearRetainingCapacity();
        self.nodes = 0;
        self.failed = false;
        self.cur = null;
        self.resolveHosts();
        self.put(&@as([header_len]u8, @splat(0)));
        return .{ .mirror = self };
    }

    fn resolveHosts(self: *SemanticMirror) void {
        self.hosts.clearRetainingCapacity();
        const ring = FocusRing{ .items = self.ring };
        for (self.ring, 0..) |c, i| {
            if (ring.radioPosition(i) == null) continue;
            const key = FocusRing.groupKey(c) orelse continue;
            const host = ring.groupHost(key) orelse continue;
            const k: u64 = @intFromPtr(key);
            var seen = false;
            for (self.hosts.items) |h| if (h.key == k) {
                seen = true;
                break;
            };
            if (seen) continue;
            self.hosts.append(self.alloc, .{ .node = host, .key = k }) catch {
                self.failed = true;
            };
        }
    }

    /// Seal the stream under `generation`. Null when the build ran out of memory.
    pub fn finish(self: *SemanticMirror, building: Building, generation: u32) ?Sealed {
        std.debug.assert(building.mirror == self);
        if (self.failed) return null;
        const body: u32 = @intCast(self.bytes.items.len - header_len);
        const h = self.bytes.items[0..header_len];
        std.mem.writeInt(u32, h[0..4], version, .little);
        std.mem.writeInt(u32, h[4..8], generation, .little);
        std.mem.writeInt(u32, h[8..12], body, .little);
        std.mem.writeInt(u32, h[12..16], self.nodes, .little);
        return .{ .mirror = self };
    }

    /// Re-stamp a sealed stream with another generation (the body, and so its hash, is unchanged).
    pub fn setGeneration(self: *SemanticMirror, sealed: Sealed, generation: u32) void {
        std.debug.assert(sealed.mirror == self);
        std.mem.writeInt(u32, self.bytes.items[4..8], generation, .little);
    }

    /// The bytes of the whole stream, header included.
    pub fn slice(self: *const SemanticMirror) []const u8 {
        return self.bytes.items;
    }

    /// A hash of the body: equal for two builds that differ only in generation.
    pub fn hash(self: *const SemanticMirror) u64 {
        if (self.bytes.items.len < header_len) return 0;
        return std.hash.Wyhash.hash(0, self.bytes.items[header_len..]);
    }

    fn put(self: *SemanticMirror, b: []const u8) void {
        if (self.failed) return;
        self.bytes.appendSlice(self.alloc, b) catch {
            self.failed = true;
        };
    }
    fn p8(self: *SemanticMirror, v: u8) void {
        self.put(&.{v});
    }
    fn p16(self: *SemanticMirror, v: u16) void {
        var b: [2]u8 = undefined;
        std.mem.writeInt(u16, &b, v, .little);
        self.put(&b);
    }
    fn p32(self: *SemanticMirror, v: u32) void {
        var b: [4]u8 = undefined;
        std.mem.writeInt(u32, &b, v, .little);
        self.put(&b);
    }
    fn p64(self: *SemanticMirror, v: u64) void {
        var b: [8]u8 = undefined;
        std.mem.writeInt(u64, &b, v, .little);
        self.put(&b);
    }
    fn pstr(self: *SemanticMirror, s: []const u8) void {
        self.p32(@intCast(s.len));
        self.put(s);
    }

    /// The node the next `open` or `tomb` is for.
    pub fn at(self: *SemanticMirror, n: *const Control) void {
        self.cur = n;
    }

    fn prect(self: *SemanticMirror, n: *const Control) void {
        const r = core.shownRect(n) orelse core.Rect{};
        if (r.w == 0 or r.h == 0) {
            for (0..4) |_| self.p32(0);
            return;
        }
        self.p32(@as(u32, r.x) * self.cell_w);
        self.p32(@as(u32, r.y) * self.cell_h);
        self.p32(@as(u32, r.w) * self.cell_w);
        self.p32(@as(u32, r.h) * self.cell_h);
    }

    pub fn open(self: *SemanticMirror, role: Role, name: []const u8, _: []const u8, state: State, verb_set: VerbSet, _: bool, value: []const u8, typed: SemanticValue) void {
        const n = self.cur orelse {
            self.failed = true; // a walk that never said which node: a mirror without keys is useless
            return;
        };
        self.nodes += 1;
        self.p8(@backingInt(Tag.open));
        self.p64(@intFromPtr(n));
        self.p8(@backingInt(role));
        var kind: u8 = no_kind;
        var num: f32 = 0;
        var num_kind: u8 = num_none;
        var range = [3]f32{ 0, 0, 0 };
        var horizontal = false;
        if (n.nativeWidget()) |wgt| {
            kind = kindCode(wgt.kind());
            switch (wgt.payload) {
                .scrollbar => |p| {
                    horizontal = p.horizontal;
                    num = if (std.math.isFinite(p.value)) p.value else 0;
                    num_kind = num_fraction;
                },
                .progress => |p| {
                    num = if (std.math.isFinite(p.value)) p.value else 0;
                    num_kind = num_fraction;
                },
                .slider, .numericupdown => |p| {
                    num = if (std.math.isFinite(p.range_value)) p.range_value else 0;
                    num_kind = num_ranged;
                    range = .{ finite(p.range_min), finite(p.range_max), finite(p.range_step) };
                },
                else => {},
            }
        }
        self.p8(kind);
        // `hovered` is left out on purpose: it changes with every pointer move and no assistive technology
        // reads it, so a hover must not change a byte of the stream.
        var st: u8 = 0;
        if (state.focused) st |= state_focused;
        if (state.tree.disabled) st |= state_disabled;
        if (state.tree.checked) st |= state_checked;
        if (state.tree.selected) st |= state_selected;
        if (state.tree.expanded) |e| st |= state_expandable | (if (e) state_expanded else 0);
        self.p8(st);
        var fl: u8 = 0;
        var group: u64 = 0;
        var pos: u16 = 0;
        var size: u16 = 0;
        const ring = FocusRing{ .items = self.ring };
        for (self.ring, 0..) |m, i| if (m == n) {
            fl |= flag_ring;
            if (ring.isTabStop(i)) fl |= flag_stop;
            if (FocusRing.groupKey(n)) |g| group = @intFromPtr(g);
            if (ring.radioPosition(i)) |rp| {
                pos = @intCast(@min(rp.pos, std.math.maxInt(u16)));
                size = @intCast(@min(rp.size, std.math.maxInt(u16)));
            }
            break;
        };
        for (self.hosts.items) |h| if (h.node == n) {
            fl |= flag_group_host;
            group = h.key;
            break;
        };
        if (n.acceptsText()) fl |= flag_text;
        if (horizontal) fl |= flag_horizontal;
        self.p8(fl);
        self.p64(group);
        self.p16(pos);
        self.p16(size);
        self.p8(if (self.mnemonic_cues and n.vtable.on_mnemonic == .activate) n.mnemonicChar() orelse 0 else 0);
        var verbs: u8 = 0;
        var vit = verb_set.iterator();
        while (vit.next()) |v| verbs |= @as(u8, 1) << @intCast(@backingInt(v));
        self.p8(verbs);
        self.p8(num_kind);
        self.p8(switch (typed) {
            .none => 0,
            .date => 1,
            .index => 2,
            .text => 3,
        });
        self.prect(n);
        self.p32(@bitCast(num));
        for (range) |f| self.p32(@bitCast(f));
        self.pstr(name);
        self.pstr(value);
        switch (typed) {
            .none => {},
            .date => |d| {
                self.p16(d.year);
                self.p8(@backingInt(d.month));
                self.p8(d.day);
            },
            .index => |ix| {
                self.p32(ix.index);
                self.p32(ix.count);
                self.pstr(ix.label);
            },
            .text => |t| self.pstr(t),
        }
        self.cur = null;
    }

    pub fn tomb(self: *SemanticMirror, role: Role) void {
        const n = self.cur orelse {
            self.failed = true;
            return;
        };
        self.nodes += 1;
        self.p8(@backingInt(Tag.tomb));
        self.p64(@intFromPtr(n));
        self.p8(@backingInt(role));
        self.prect(n);
        self.cur = null;
    }

    pub fn close(self: *SemanticMirror, _: Role) void {
        self.p8(@backingInt(Tag.close));
    }

    pub fn layer(self: *SemanticMirror, keys: bool) void {
        self.p8(@backingInt(Tag.layer));
        self.p8(@intFromBool(keys));
    }
};

pub const Rect32 = struct { x: u32 = 0, y: u32 = 0, w: u32 = 0, h: u32 = 0 };

pub const Typed = union(enum) {
    none,
    date: struct { year: u16, month: u8, day: u8 },
    index: struct { index: u32, count: u32, label: []const u8 },
    text: []const u8,
};

pub const Open = struct {
    key: u64,
    role: Role,
    kind: ?WidgetKind,
    state: State,
    ring: bool,
    /// A ring member the ring's Tab stops on (`FocusRing.isTabStop`); the group's one member for a grouped control.
    tab_stop: bool,
    /// The key of the group a ring member belongs to (a radio group, a ToolBar); 0 for none.
    group: u64,
    /// A radio's 1-based position in its group and the group's size (ring order); 0, 0 for a node that is no radio.
    group_pos: u32,
    group_size: u32,
    /// The access key that activates the node (ASCII lowercase), 0 for none.
    mnemonic: u8,
    /// The node is a radio group's host: the named container the page makes the `radiogroup`; `group` is then the group's key.
    group_host: bool,
    accepts_text: bool,
    /// A scroll bar laid out left to right; false for a vertical bar and for every other node.
    horizontal: bool,
    verbs: u8,
    /// `num_none`, `num_fraction` (`num` in 0..1) or `num_ranged` (`num` in the control's units, with `min`, `max`, `step`).
    num_kind: u8,
    num: ?f32,
    /// A ranged node's bounds and step; zero otherwise.
    min: f32,
    max: f32,
    step: f32,
    rect: Rect32,
    name: []const u8,
    value: []const u8,
    typed: Typed,

    pub fn has(self: Open, v: Verb) bool {
        return self.verbs & (@as(u8, 1) << @intCast(@backingInt(v))) != 0;
    }
};

pub const Tomb = struct { key: u64, role: Role, rect: Rect32 };

/// One decoded record, for tests (and any in-process consumer).
pub const Record = union(enum) {
    open: Open,
    tomb: Tomb,
    close,
    layer: bool,
};

/// Decodes a stream. `next` answers null at the end and on a malformed stream (`ok` then false).
pub const Reader = struct {
    bytes: []const u8,
    pos: usize,
    end: usize,
    ok: bool = true,
    generation: u32,
    node_count: u32,

    pub fn init(bytes: []const u8) ?Reader {
        if (bytes.len < header_len) return null;
        if (std.mem.readInt(u32, bytes[0..4], .little) != version) return null;
        const body = std.mem.readInt(u32, bytes[8..12], .little);
        if (header_len + @as(usize, body) != bytes.len) return null;
        return .{
            .bytes = bytes,
            .pos = header_len,
            .end = bytes.len,
            .generation = std.mem.readInt(u32, bytes[4..8], .little),
            .node_count = std.mem.readInt(u32, bytes[12..16], .little),
        };
    }

    fn take(self: *Reader, n: usize) ?[]const u8 {
        if (self.pos + n > self.end) {
            self.ok = false;
            return null;
        }
        const s = self.bytes[self.pos..][0..n];
        self.pos += n;
        return s;
    }
    fn g8(self: *Reader) ?u8 {
        return (self.take(1) orelse return null)[0];
    }
    fn g16(self: *Reader) ?u16 {
        return std.mem.readInt(u16, (self.take(2) orelse return null)[0..2], .little);
    }
    fn g32(self: *Reader) ?u32 {
        return std.mem.readInt(u32, (self.take(4) orelse return null)[0..4], .little);
    }
    fn g64(self: *Reader) ?u64 {
        return std.mem.readInt(u64, (self.take(8) orelse return null)[0..8], .little);
    }
    fn gstr(self: *Reader) ?[]const u8 {
        const n = self.g32() orelse return null;
        return self.take(n);
    }
    fn grect(self: *Reader) ?Rect32 {
        const x = self.g32() orelse return null;
        const y = self.g32() orelse return null;
        const w = self.g32() orelse return null;
        const h = self.g32() orelse return null;
        return .{ .x = x, .y = y, .w = w, .h = h };
    }
    fn grole(self: *Reader) ?Role {
        const v = self.g8() orelse return null;
        const r = std.enums.fromInt(Role, v);
        if (r == null) self.ok = false;
        return r;
    }

    pub fn next(self: *Reader) ?Record {
        if (self.pos >= self.end) return null;
        const tb = self.g8() orelse return null;
        const t = std.enums.fromInt(Tag, tb) orelse {
            self.ok = false;
            return null;
        };
        switch (t) {
            .close => return .close,
            .layer => return .{ .layer = (self.g8() orelse return null) != 0 },
            .tomb => {
                const key = self.g64() orelse return null;
                const role = self.grole() orelse return null;
                const rect = self.grect() orelse return null;
                return .{ .tomb = .{ .key = key, .role = role, .rect = rect } };
            },
            .open => {
                const key = self.g64() orelse return null;
                const role = self.grole() orelse return null;
                const kind_b = self.g8() orelse return null;
                const st = self.g8() orelse return null;
                const fl = self.g8() orelse return null;
                const group = self.g64() orelse return null;
                const gpos = self.g16() orelse return null;
                const gsize = self.g16() orelse return null;
                const mnem = self.g8() orelse return null;
                const verbs = self.g8() orelse return null;
                const num_kind = self.g8() orelse return null;
                if (num_kind > num_ranged) {
                    self.ok = false;
                    return null;
                }
                const typed_tag = self.g8() orelse return null;
                const rect = self.grect() orelse return null;
                const num: f32 = @bitCast(self.g32() orelse return null);
                const rmin: f32 = @bitCast(self.g32() orelse return null);
                const rmax: f32 = @bitCast(self.g32() orelse return null);
                const rstep: f32 = @bitCast(self.g32() orelse return null);
                const name = self.gstr() orelse return null;
                const value = self.gstr() orelse return null;
                const typed: Typed = switch (typed_tag) {
                    0 => .none,
                    1 => blk: {
                        const y = self.g16() orelse return null;
                        const m = self.g8() orelse return null;
                        const d = self.g8() orelse return null;
                        break :blk .{ .date = .{ .year = y, .month = m, .day = d } };
                    },
                    2 => blk: {
                        const i = self.g32() orelse return null;
                        const c = self.g32() orelse return null;
                        const l = self.gstr() orelse return null;
                        break :blk .{ .index = .{ .index = i, .count = c, .label = l } };
                    },
                    3 => .{ .text = self.gstr() orelse return null },
                    else => {
                        self.ok = false;
                        return null;
                    },
                };
                return .{ .open = .{
                    .key = key,
                    .role = role,
                    .kind = if (kind_b == no_kind) null else kindFromCode(kind_b),
                    .state = .{
                        .focused = st & state_focused != 0,
                        .tree = .{
                            .disabled = st & state_disabled != 0,
                            .checked = st & state_checked != 0,
                            .selected = st & state_selected != 0,
                            .expanded = if (st & state_expandable != 0) st & state_expanded != 0 else null,
                        },
                    },
                    .ring = fl & flag_ring != 0,
                    .tab_stop = fl & flag_stop != 0,
                    .group = group,
                    .group_pos = gpos,
                    .group_size = gsize,
                    .mnemonic = mnem,
                    .group_host = fl & flag_group_host != 0,
                    .accepts_text = fl & flag_text != 0,
                    .horizontal = fl & flag_horizontal != 0,
                    .verbs = verbs,
                    .num_kind = num_kind,
                    .num = if (num_kind != num_none) num else null,
                    .min = rmin,
                    .max = rmax,
                    .step = rstep,
                    .rect = rect,
                    .name = name,
                    .value = value,
                    .typed = typed,
                } };
            },
        }
    }
};

// ── tests ───────────────────────────────────────────────────────────────────────────────────────
const testing = std.testing;
const projection = @import("projection.zig");
const controls = @import("../controls/controls.zig");

fn rowsTree(n: usize, rows: []controls.TextBlock, kids: []*Control) void {
    for (rows[0..n], 0..) |*r, i| {
        r.* = controls.TextBlock.init("row");
        r.control.role = .label;
        kids[i] = &r.control;
    }
}

test "mirror: a tree of more than 64 nodes mirrors whole (the wire's 64-event cap does not apply)" {
    var rows: [100]controls.TextBlock = undefined;
    var kids: [100]*Control = undefined;
    rowsTree(100, &rows, &kids);
    var root = controls.StackPanel.init(&kids);
    var m = SemanticMirror.init(testing.allocator);
    defer m.deinit();
    const bld = m.begin();
    projection.semanticView(&root.control, .{ .host_focused = true, .overlay = null }, &m);
    try testing.expect(m.finish(bld, 1) != null);
    var rd = Reader.init(m.slice()).?;
    try testing.expectEqual(@as(u32, 101), rd.node_count);
    var opens: usize = 0;
    while (rd.next()) |r| {
        if (r == .open) opens += 1;
    }
    try testing.expect(rd.ok);
    try testing.expectEqual(@as(usize, 101), opens);
}

test "mirror: every wire kind code round-trips and is unique" {
    var seen: [256]bool = @splat(false);
    inline for (kind_codes) |e| {
        try testing.expect(!seen[e[1]]);
        seen[e[1]] = true;
        try testing.expectEqual(e[1], kindCode(e[0]));
        try testing.expectEqual(@as(?WidgetKind, e[0]), kindFromCode(e[1]));
    }
    // the four kinds a target may draw itself or realize natively are wire-stable from version 8
    try testing.expectEqual(@as(u8, 23), kindCode(.calendar));
    try testing.expectEqual(@as(u8, 24), kindCode(.datepicker));
    try testing.expectEqual(@as(u8, 25), kindCode(.timepicker));
    try testing.expectEqual(@as(u8, 26), kindCode(.separator));
    try testing.expectEqual(kind_other, kindCode(.rebar));
    try testing.expect(kindFromCode(kind_other) == null);
}

test "mirror: a node carries its key, kind, verbs under caps, name and value; hover changes no byte" {
    var btn = controls.Button.init("Go", &.{ .{ .verb = .invoke }, .{ .verb = .toggle, .cap = @fromBackingInt(@intCast(7)) } });
    var kids = [_]*Control{&btn.control};
    var root = controls.StackPanel.init(&kids);
    var m = SemanticMirror.init(testing.allocator);
    defer m.deinit();
    m.ring = &kids;
    const bld = m.begin();
    projection.semanticView(&root.control, .{ .host_focused = true, .overlay = null }, &m);
    _ = m.finish(bld, 1);
    const h0 = m.hash();
    var rd = Reader.init(m.slice()).?;
    _ = rd.next(); // the panel
    const b = rd.next().?.open;
    try testing.expectEqual(@as(u64, @intFromPtr(&btn.control)), b.key);
    try testing.expectEqualStrings("Go", b.name);
    try testing.expect(b.has(.invoke) and !b.has(.toggle)); // the toggle's cap is not held
    try testing.expect(b.ring);
    btn.control.sem_state.hovered = true;
    const bld2 = m.begin();
    projection.semanticView(&root.control, .{ .host_focused = true, .overlay = null }, &m);
    _ = m.finish(bld2, 2);
    try testing.expectEqual(h0, m.hash()); // generation 2 vs 1 and a hover: the same body
}

test "mirror: a radio group and a toolbar carry one group key per member and exactly one Tab stop, the checked radio and the last-focused button" {
    var sig = @import("../reactivity/signal.zig").Signal(usize).init(1);
    var r0 = controls.RadioButton.init("a", 0, &sig);
    var r1 = controls.RadioButton.init("b", 1, &sig);
    var r2 = controls.RadioButton.init("c", 2, &sig);
    var b0 = controls.Button.init("x", &.{.{ .verb = .invoke }});
    var b1 = controls.Button.init("y", &.{.{ .verb = .invoke }});
    var tb_kids = [_]*Control{ &b0.control, &b1.control };
    var tb = controls.ToolBar.init(&tb_kids);
    var plain = controls.Button.init("p", &.{.{ .verb = .invoke }});
    var kids = [_]*Control{ &r0.control, &r1.control, &r2.control, &tb.control, &plain.control };
    var root = controls.StackPanel.init(&kids);
    b0.control.parent = &tb.control; // `measure` wires this; the ring finds the roving container through it
    b1.control.parent = &tb.control;
    var ring_items = [_]*Control{ &r0.control, &r1.control, &r2.control, &b0.control, &b1.control, &plain.control };
    tb.current = &b1.control; // the toolbar's roving stop is its last-focused child
    var m = SemanticMirror.init(testing.allocator);
    defer m.deinit();
    m.ring = &ring_items;
    const bld = m.begin();
    projection.semanticView(&root.control, .{ .host_focused = true, .overlay = null }, &m);
    try testing.expect(m.finish(bld, 1) != null);
    var rd = Reader.init(m.slice()).?;
    var radios: [3]Open = undefined;
    var rn: usize = 0;
    var tool: ?Open = null;
    var btns: [2]Open = undefined;
    var bn: usize = 0;
    var pl: ?Open = null;
    while (rd.next()) |r| if (r == .open) {
        const o = r.open;
        switch (o.kind orelse continue) {
            .radio => {
                radios[rn] = o;
                rn += 1;
            },
            .toolbar => tool = o,
            .button => if (o.name.len == 1 and o.name[0] == 'p') {
                pl = o;
            } else {
                btns[bn] = o;
                bn += 1;
            },
            else => {},
        }
    };
    try testing.expectEqual(@as(usize, 3), rn);
    try testing.expect(radios[0].group != 0 and radios[0].group == radios[1].group and radios[1].group == radios[2].group);
    try testing.expectEqual(@as(u64, @intFromPtr(&sig)), radios[0].group);
    try testing.expect(!radios[0].tab_stop and radios[1].tab_stop and !radios[2].tab_stop); // the checked radio
    try testing.expectEqual(@as(u64, @intFromPtr(&tb.control)), tool.?.key);
    try testing.expectEqual(tool.?.key, btns[0].group);
    try testing.expectEqual(tool.?.key, btns[1].group);
    try testing.expect(!btns[0].tab_stop and btns[1].tab_stop);
    try testing.expectEqual(@as(u64, 0), pl.?.group); // an ungrouped control is its own stop
    try testing.expect(pl.?.tab_stop);
}

test "mirror: the named exclusive container of a radio group is its host; radios carry position and size; an unhosted group flags nothing" {
    const Sig = @import("../reactivity/signal.zig").Signal(usize);
    var sig = Sig.init(0);
    var r0 = controls.RadioButton.init("a", 0, &sig);
    var r1 = controls.RadioButton.init("b", 1, &sig);
    var r2 = controls.RadioButton.init("c", 2, &sig);
    var inner_kids = [_]*Control{ &r1.control, &r2.control };
    var inner = controls.StackPanel.init(&inner_kids); // an unnamed intermediate
    var row_kids = [_]*Control{ &r0.control, &inner.control };
    var row = controls.StackPanel.init(&row_kids);
    row.control.name = "Size";
    var sig2 = Sig.init(0);
    var ua = controls.RadioButton.init("u", 0, &sig2);
    var ub = controls.RadioButton.init("v", 1, &sig2);
    var ukids = [_]*Control{ &ua.control, &ub.control };
    var unnamed = controls.StackPanel.init(&ukids);
    var plain = controls.Button.init("p", &.{.{ .verb = .invoke }});
    var top_kids = [_]*Control{ &row.control, &unnamed.control, &plain.control };
    var root = controls.StackPanel.init(&top_kids);
    r1.control.parent = &inner.control;
    r2.control.parent = &inner.control;
    inner.control.parent = &row.control;
    r0.control.parent = &row.control;
    ua.control.parent = &unnamed.control;
    ub.control.parent = &unnamed.control;
    row.control.parent = &root.control;
    unnamed.control.parent = &root.control;
    var ring_items = [_]*Control{ &r0.control, &r1.control, &r2.control, &ua.control, &ub.control, &plain.control };
    var m = SemanticMirror.init(testing.allocator);
    defer m.deinit();
    m.ring = &ring_items;
    const bld = m.begin();
    projection.semanticView(&root.control, .{ .host_focused = true, .overlay = null }, &m);
    try testing.expect(m.finish(bld, 1) != null);
    var rd = Reader.init(m.slice()).?;
    var hosts: usize = 0;
    var radio_n: usize = 0;
    while (rd.next()) |r| if (r == .open) {
        const o = r.open;
        if (o.key == @intFromPtr(&row.control)) {
            try testing.expect(o.group_host);
            try testing.expectEqual(@as(u64, @intFromPtr(&sig)), o.group);
            try testing.expectEqual(@as(u32, 0), o.group_size);
            hosts += 1;
        } else {
            try testing.expect(!o.group_host); // the unnamed container and the unhosted group flag nothing
        }
        if (o.kind == .radio) {
            radio_n += 1;
            const in_first = o.key == @intFromPtr(&r0.control) or o.key == @intFromPtr(&r1.control) or o.key == @intFromPtr(&r2.control);
            try testing.expectEqual(@as(u32, if (in_first) 3 else 2), o.group_size);
            try testing.expect(o.group_pos >= 1 and o.group_pos <= o.group_size);
            if (o.key == @intFromPtr(&r2.control)) try testing.expectEqual(@as(u32, 3), o.group_pos);
        } else if (o.key == @intFromPtr(&plain.control)) {
            try testing.expectEqual(@as(u32, 0), o.group_size);
            try testing.expectEqual(@as(u32, 0), o.group_pos);
        }
    };
    try testing.expectEqual(@as(usize, 1), hosts);
    try testing.expectEqual(@as(usize, 5), radio_n);
}

test "mirror: a scroll bar carries its axis, so a page can send the arrow that moves it" {
    var v = controls.ScrollBar.initNamed("v", .vertical);
    var h = controls.ScrollBar.initNamed("h", .horizontal);
    var kids = [_]*Control{ &v.control, &h.control };
    var root = controls.StackPanel.init(&kids);
    var m = SemanticMirror.init(testing.allocator);
    defer m.deinit();
    const bld = m.begin();
    projection.semanticView(&root.control, .{ .host_focused = true, .overlay = null }, &m);
    try testing.expect(m.finish(bld, 1) != null);
    var rd = Reader.init(m.slice()).?;
    _ = rd.next(); // the panel
    const a = rd.next().?.open;
    _ = rd.next(); // close
    const b = rd.next().?.open;
    try testing.expectEqual(@as(?WidgetKind, .scrollbar), a.kind);
    try testing.expect(!a.horizontal);
    try testing.expect(b.horizontal);
}

test "mirror: the open record carries the access key of a control it activates, not a caption's, and none when the cues are off" {
    var btn = controls.Button.init("&Save", &.{});
    var cap = controls.TextBlock.init("&Name");
    cap.control.mnemonics = true; // a caption's key moves focus: nothing for aria-keyshortcuts
    var kids = [_]*Control{ &btn.control, &cap.control };
    var root = controls.StackPanel.init(&kids);
    var m = SemanticMirror.init(testing.allocator);
    defer m.deinit();
    m.ring = kids[0..1];
    for ([_]bool{ true, false }) |cues| {
        m.mnemonic_cues = cues;
        const bld = m.begin();
        projection.semanticView(&root.control, .{ .host_focused = true, .overlay = null }, &m);
        _ = m.finish(bld, 1);
        var rd = Reader.init(m.slice()).?;
        _ = rd.next(); // the panel
        const b = rd.next().?.open;
        try testing.expectEqualStrings("Save", b.name);
        try testing.expectEqual(@as(u8, if (cues) 's' else 0), b.mnemonic);
        _ = rd.next(); // close
        const c = rd.next().?.open;
        try testing.expectEqual(@as(u8, 0), c.mnemonic);
    }
}

test "mirror: a ranged node carries its units, a fraction its normalized value, and the header says the stream version" {
    var sl = try controls.Slider.init(.{ .min = 0, .max = 10, .step = 1, .value = 5 });
    var sb = controls.ScrollBar.initNamed("v", .vertical);
    var nud = try controls.NumericUpDown.init(.{ .min = -4, .max = 20, .step = 2, .value = 6 });
    var kids = [_]*Control{ &sl.control, &sb.control, &nud.control };
    var root = controls.StackPanel.init(&kids);
    var m = SemanticMirror.init(testing.allocator);
    defer m.deinit();
    const bld = m.begin();
    projection.semanticView(&root.control, .{ .host_focused = true, .overlay = null }, &m);
    try testing.expect(m.finish(bld, 1) != null);
    try testing.expectEqual(@as(u32, version), std.mem.readInt(u32, m.slice()[0..4], .little));
    var rd = Reader.init(m.slice()).?;
    _ = rd.next(); // the panel
    const a = rd.next().?.open;
    _ = rd.next(); // close
    const b = rd.next().?.open;
    try testing.expectEqual(num_ranged, a.num_kind);
    try testing.expectEqual(@as(?f32, 5), a.num);
    try testing.expectEqual(@as(f32, 0), a.min);
    try testing.expectEqual(@as(f32, 10), a.max);
    try testing.expectEqual(@as(f32, 1), a.step);
    try testing.expectEqual(num_fraction, b.num_kind);
    try testing.expectEqual(@as(f32, 0), b.min);
    try testing.expectEqual(@as(f32, 0), b.max);
    try testing.expectEqual(@as(f32, 0), b.step);
    _ = rd.next(); // close
    const c = rd.next().?.open; // a NumericUpDown is ranged too: its raw value with its own bounds and step
    try testing.expectEqual(num_ranged, c.num_kind);
    try testing.expectEqual(@as(?f32, 6), c.num);
    try testing.expectEqual(@as(f32, -4), c.min);
    try testing.expectEqual(@as(f32, 20), c.max);
    try testing.expectEqual(@as(f32, 2), c.step);
}

test "mirror: a stream is sealed by the token begin hands out, and a generation is stamped by the token finish hands out" {
    // `finish` takes a `Building` and `setGeneration` a `Sealed`: calling either with no begin/finish before
    // it has nothing to pass, so the call-order mistakes (a finish that underflows an empty buffer, a
    // re-stamp of a stream that was never sealed) do not compile.
    try testing.expect(@typeInfo(@TypeOf(SemanticMirror.finish)).@"fn".param_types[1].? == SemanticMirror.Building);
    try testing.expect(@typeInfo(@TypeOf(SemanticMirror.setGeneration)).@"fn".param_types[1].? == SemanticMirror.Sealed);
    var lbl = controls.TextBlock.init("x");
    var m = SemanticMirror.init(testing.allocator);
    defer m.deinit();
    const building = m.begin();
    projection.semanticView(&lbl.control, .{ .host_focused = true, .overlay = null }, &m);
    const sealed = m.finish(building, 1).?;
    m.setGeneration(sealed, 9);
    try testing.expectEqual(@as(u32, 9), Reader.init(m.slice()).?.generation);

    // A build that failed has no seal to stamp.
    var failing = std.testing.FailingAllocator.init(testing.allocator, .{ .fail_index = 0 });
    var f = SemanticMirror.init(failing.allocator());
    const fb = f.begin();
    projection.semanticView(&lbl.control, .{ .host_focused = true, .overlay = null }, &f);
    try testing.expect(f.finish(fb, 1) == null);
}

// ── prism_web.js carries copies of these tables (it is a page script, with no way to import Zig); this reads the
// committed script and compares every literal with the declaration it mirrors, so a Role/Verb/kind/bit change fails here
// until the page's table follows it. ─────────────────────────────────────────────────────────────────────────────
const prism_web_js = @embedFile("../backends/web/prism_web.js");

/// The text between the bracket that opens `const <name> = ...` and its close (the page's tables are flat).
fn jsTable(comptime name: []const u8) ![]const u8 {
    const key = "const " ++ name ++ " = ";
    const at = std.mem.find(u8, prism_web_js, key) orelse return error.TableMissing;
    const open = std.mem.findAnyPos(u8, prism_web_js, at, "{[") orelse return error.TableMissing;
    const close = std.mem.findAnyPos(u8, prism_web_js, open, "}]") orelse return error.TableMissing;
    return prism_web_js[open + 1 .. close];
}

/// The `,`-separated entries of a table body, trimmed; whitespace after a trailing comma is no entry.
const JsEntries = struct {
    it: std.mem.TokenIterator(u8, .any),
    fn next(self: *JsEntries) ?[]const u8 {
        while (self.it.next()) |e| {
            const t = std.mem.trim(u8, e, " \n\t\r");
            if (t.len > 0) return t;
        }
        return null;
    }
};
fn jsEntries(body: []const u8) JsEntries {
    return .{ .it = std.mem.tokenizeAny(u8, body, ",") };
}

/// `NAME: <int>` entries of a frozen object against `expected` (name, value) pairs, in order, none missing or extra.
fn expectJsInts(comptime table: []const u8, comptime expected: anytype) !void {
    var it = jsEntries(try jsTable(table));
    inline for (expected) |e| {
        const entry = it.next() orelse {
            std.debug.print("prism_web.js {s}: missing {s}\n", .{ table, e[0] });
            return error.TableMismatch;
        };
        var buf: [96]u8 = undefined;
        const want = try std.fmt.bufPrint(&buf, "{s}: {d}", .{ e[0], e[1] });
        if (!std.mem.eql(u8, entry, want)) {
            std.debug.print("prism_web.js {s}: has `{s}`, the Zig table says `{s}`\n", .{ table, entry, want });
            return error.TableMismatch;
        }
    }
    if (it.next()) |extra| {
        std.debug.print("prism_web.js {s}: extra entry `{s}`\n", .{ table, extra });
        return error.TableMismatch;
    }
}

fn upper(comptime s: []const u8) []const u8 {
    var b: [s.len]u8 = undefined;
    for (s, 0..) |c, i| b[i] = std.ascii.toUpper(c);
    const f = b;
    return &f;
}

test "prism_web.js: MIRROR_VERSION is the stream version" {
    const key = "const MIRROR_VERSION = ";
    const at = std.mem.find(u8, prism_web_js, key) orelse return error.TableMissing;
    const rest = prism_web_js[at + key.len ..];
    const end = std.mem.findScalar(u8, rest, ';') orelse return error.TableMissing;
    try testing.expectEqual(version, try std.fmt.parseInt(u32, rest[0..end], 10));
}

test "prism_web.js: ROLES lists every Role in ordinal order" {
    var it = jsEntries(try jsTable("ROLES"));
    inline for (@typeInfo(Role).@"enum".field_names) |name| {
        const want = "\"" ++ name ++ "\"";
        try testing.expectEqualStrings(want, it.next() orelse return error.TableMismatch);
    }
    try testing.expect(it.next() == null);
}

test "prism_web.js: KINDS carries every wire kind code under the WidgetKind's name, and nothing else" {
    var it = jsEntries(try jsTable("KINDS"));
    var n: usize = 0;
    while (it.next()) |entry| : (n += 1) {
        const colon = std.mem.findScalar(u8, entry, ':') orelse return error.TableMismatch;
        const code = try std.fmt.parseInt(u8, entry[0..colon], 10);
        const kind = kindFromCode(code) orelse {
            std.debug.print("prism_web.js KINDS: code {d} names no WidgetKind\n", .{code});
            return error.TableMismatch;
        };
        var buf: [64]u8 = undefined;
        try testing.expectEqualStrings(try std.fmt.bufPrint(&buf, "\"{s}\"", .{@tagName(kind)}), std.mem.trim(u8, entry[colon + 1 ..], " "));
    }
    try testing.expectEqual(kind_codes.len, n);
}

test "prism_web.js: VERB, the record tags and the state and flag bits are the Zig ones" {
    const verbs = comptime blk: {
        var out: [@typeInfo(Verb).@"enum".field_names.len]struct { []const u8, u8 } = undefined;
        for (@typeInfo(Verb).@"enum".field_names, @typeInfo(Verb).@"enum".field_values, 0..) |name, v, i| out[i] = .{ upper(name), @intCast(v) };
        break :blk out;
    };
    try expectJsInts("VERB", verbs);
    try expectJsInts("MIRROR_TAG", .{ .{ "OPEN", @backingInt(Tag.open) }, .{ "TOMB", @backingInt(Tag.tomb) }, .{ "CLOSE", @backingInt(Tag.close) }, .{ "LAYER", @backingInt(Tag.layer) } });
    try expectJsInts("MIRROR_STATE", .{
        .{ "FOCUSED", state_focused },   .{ "DISABLED", state_disabled },     .{ "CHECKED", state_checked },
        .{ "SELECTED", state_selected }, .{ "EXPANDABLE", state_expandable }, .{ "EXPANDED", state_expanded },
    });
    try expectJsInts("MIRROR_FLAG", .{ .{ "RING", flag_ring }, .{ "TEXT", flag_text }, .{ "HORIZONTAL", flag_horizontal }, .{ "STOP", flag_stop }, .{ "GROUP_HOST", flag_group_host } });
}
