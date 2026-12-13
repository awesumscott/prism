//! Test-only synthetic TrueType builders: a big-endian byte writer, the sfnt directory assembler and the
//! small required tables (head, maxp, hhea, hmtx, loca, a format-4 cmap), shared by the `ttf.zig` and
//! `glyph_atlas.zig` tests so no font file has to be checked in. Every builder allocates from the allocator
//! it is given (tests pass an arena) and returns bytes owned by it.

const std = @import("std");

/// A tiny big-endian writer.
pub const Buf = struct {
    list: std.ArrayList(u8),
    a: std.mem.Allocator,
    pub fn init(a: std.mem.Allocator) Buf {
        return .{ .list = .empty, .a = a };
    }
    pub fn u8v(self: *Buf, v: u8) !void {
        try self.list.append(self.a, v);
    }
    pub fn u16v(self: *Buf, v: u16) !void {
        try self.list.append(self.a, @intCast(v >> 8));
        try self.list.append(self.a, @intCast(v & 0xFF));
    }
    pub fn i16v(self: *Buf, v: i16) !void {
        try self.u16v(@bitCast(v));
    }
    pub fn u32v(self: *Buf, v: u32) !void {
        try self.u16v(@intCast(v >> 16));
        try self.u16v(@intCast(v & 0xFFFF));
    }
    pub fn tag(self: *Buf, s: []const u8) !void {
        try self.list.appendSlice(self.a, s);
    }
    pub fn padTo(self: *Buf, n: usize) !void {
        while (self.list.items.len < n) try self.u8v(0);
    }
    pub fn bytes(self: *const Buf) []u8 {
        return self.list.items;
    }
};

pub const Table = struct { tag: []const u8, body: []const u8 };

/// Write the sfnt header + table records (4-byte-aligned bodies) for an arbitrary table set. The tag order
/// is the caller's; the parser indexes by tag, not position.
pub fn writeSfnt(a: std.mem.Allocator, tables: []const Table) ![]u8 {
    var out = Buf.init(a);
    try out.u32v(0x00010000); // sfnt version
    try out.u16v(@intCast(tables.len));
    try out.u16v(0);
    try out.u16v(0);
    try out.u16v(0); // searchRange/entrySelector/rangeShift (unused by parser)
    const offs = try a.alloc(usize, tables.len);
    var acc: usize = 12 + tables.len * 16;
    for (tables, 0..) |t, k| {
        offs[k] = acc;
        acc += (t.body.len + 3) & ~@as(usize, 3);
    }
    for (tables, 0..) |t, k| {
        try out.tag(t.tag);
        try out.u32v(0); // checksum (unused)
        try out.u32v(@intCast(offs[k]));
        try out.u32v(@intCast(t.body.len));
    }
    for (tables, 0..) |t, k| {
        try out.padTo(offs[k]);
        try out.list.appendSlice(a, t.body);
    }
    return out.list.items;
}

/// `head` (54 bytes): unitsPerEm at 18, indexToLocFormat at 50.
pub fn head(a: std.mem.Allocator, upem: u16, loc_long: bool) ![]u8 {
    var h = Buf.init(a);
    try h.u32v(0x00010000); // version
    try h.u32v(0x00010000); // fontRevision
    try h.u32v(0); // checkSumAdjustment
    try h.u32v(0x5F0F3CF5); // magicNumber
    try h.u16v(0); // flags
    try h.u16v(upem); // unitsPerEm (offset 18)
    try h.padTo(36); // created + modified
    try h.i16v(0);
    try h.i16v(0);
    try h.i16v(1000);
    try h.i16v(1000); // bbox
    try h.u16v(0); // macStyle
    try h.u16v(8); // lowestRecPPEM
    try h.i16v(2); // fontDirectionHint
    try h.i16v(if (loc_long) 1 else 0); // indexToLocFormat (offset 50)
    try h.i16v(0); // glyphDataFormat
    try h.padTo(54);
    return h.bytes();
}

/// `maxp`: version + numGlyphs (6 bytes).
pub fn maxp(a: std.mem.Allocator, num_glyphs: u16) ![]u8 {
    var m = Buf.init(a);
    try m.u32v(0x00010000);
    try m.u16v(num_glyphs);
    return m.bytes();
}

/// `hhea` (36 bytes): numberOfHMetrics at offset 34.
pub fn hhea(a: std.mem.Allocator, num_h_metrics: u16) ![]u8 {
    var h = Buf.init(a);
    try h.u32v(0x00010000); // version
    try h.i16v(800); // ascender
    try h.i16v(-200); // descender
    try h.padTo(34);
    try h.u16v(num_h_metrics);
    return h.bytes();
}

pub const HMetric = struct { advance: u16, lsb: i16 };

pub fn hmtx(a: std.mem.Allocator, metrics: []const HMetric) ![]u8 {
    var h = Buf.init(a);
    for (metrics) |m| {
        try h.u16v(m.advance);
        try h.i16v(m.lsb);
    }
    return h.bytes();
}

/// `loca` from glyph-record start offsets (n + 1 of them): short stores offset / 2, long stores offset.
pub fn loca(a: std.mem.Allocator, loc_long: bool, offsets: []const usize) ![]u8 {
    var l = Buf.init(a);
    for (offsets) |o| {
        if (loc_long) try l.u32v(@intCast(o)) else try l.u16v(@intCast(o / 2));
    }
    return l.bytes();
}

pub const Seg4 = struct { start: u16, end: u16, delta: i16 };

/// `cmap` with one (3,1) format-4 subtable of delta-mapped segments (sorted by end) plus the 0xFFFF
/// terminator segment.
pub fn cmap4(a: std.mem.Allocator, segs: []const Seg4) ![]u8 {
    var c = Buf.init(a);
    try c.u16v(0); // version
    try c.u16v(1); // numTables
    try c.u16v(3); // platformID
    try c.u16v(1); // encodingID
    try c.u32v(12); // subtable offset
    const n = segs.len + 1;
    const sub_start = c.list.items.len;
    try c.u16v(4); // format
    try c.u16v(0); // length (patched)
    try c.u16v(0); // language
    try c.u16v(@intCast(n * 2)); // segCountX2
    try c.u16v(0); // searchRange (unused by parser)
    try c.u16v(0); // entrySelector
    try c.u16v(0); // rangeShift
    for (segs) |s| try c.u16v(s.end);
    try c.u16v(0xFFFF);
    try c.u16v(0); // reservedPad
    for (segs) |s| try c.u16v(s.start);
    try c.u16v(0xFFFF);
    for (segs) |s| try c.i16v(s.delta);
    try c.u16v(1); // terminator delta (0xFFFF + 1 = 0)
    for (0..n) |_| try c.u16v(0); // idRangeOffset: use the delta directly
    const sub_len = c.list.items.len - sub_start;
    c.list.items[sub_start + 2] = @intCast(sub_len >> 8);
    c.list.items[sub_start + 3] = @intCast(sub_len & 0xFF);
    return c.bytes();
}

/// One simple-glyph record: a filled square from (100,0)..(900,800) in font units.
pub fn squareGlyph(g: *Buf) !void {
    try g.i16v(1); // numberOfContours
    try g.i16v(100); // xMin
    try g.i16v(0); // yMin
    try g.i16v(900); // xMax
    try g.i16v(800); // yMax
    try g.u16v(3); // endPtsOfContours[0] = 3 (4 points)
    try g.u16v(0); // instructionLength
    try g.u8v(0x01); // 4 on-curve points, long deltas
    try g.u8v(0x01);
    try g.u8v(0x01);
    try g.u8v(0x01);
    try g.i16v(100); // x deltas -> 100,900,900,100
    try g.i16v(800);
    try g.i16v(0);
    try g.i16v(-800);
    try g.i16v(0); // y deltas -> 0,0,800,800
    try g.i16v(0);
    try g.i16v(800);
    try g.i16v(0);
}

/// A composite record of `n` components, each ARG_1_AND_2_ARE_WORDS | ARGS_ARE_XY_VALUES referencing
/// `component_gid` at offset (0, 0).
pub fn compositeGlyph(g: *Buf, component_gid: u16, n: usize) !void {
    try g.i16v(-1); // numberOfContours < 0
    try g.i16v(0);
    try g.i16v(0);
    try g.i16v(1000);
    try g.i16v(1000); // bbox
    for (0..n) |k| {
        const more: u16 = if (k + 1 < n) 0x0020 else 0;
        try g.u16v(0x0003 | more);
        try g.u16v(component_gid);
        try g.i16v(0);
        try g.i16v(0);
    }
}

pub const FontOpts = struct {
    upem: u16 = 1000,
    loc_long: bool = false,
    /// cmap table body; default maps 'X' (0x58) to gid 1.
    cmap: ?[]const u8 = null,
    /// Replace the generated `loca` (to forge out-of-range offsets).
    loca: ?[]const u8 = null,
    kern: ?[]const u8 = null,
    /// hmtx entries (one per glyph); default advance 1000, lsb 0 for every glyph.
    metrics: ?[]const HMetric = null,
};

/// A font whose glyph `g` has the raw `glyf` record `records[g]` (empty = no outline). Every glyph has
/// advance 1000 and lsb 0 unless `metrics` says otherwise; numberOfHMetrics = glyph count.
pub fn fontFromGlyphs(a: std.mem.Allocator, records: []const []const u8, o: FontOpts) ![]u8 {
    const n = records.len;
    var glyf = Buf.init(a);
    const offsets = try a.alloc(usize, n + 1);
    for (records, 0..) |r, i| {
        offsets[i] = glyf.list.items.len;
        try glyf.list.appendSlice(a, r);
        try glyf.padTo((glyf.list.items.len + 3) & ~@as(usize, 3)); // keeps short-loca offsets even
    }
    offsets[n] = glyf.list.items.len;
    const metrics = o.metrics orelse blk: {
        const m = try a.alloc(HMetric, n);
        @memset(m, .{ .advance = 1000, .lsb = 0 });
        break :blk m;
    };
    const cm = o.cmap orelse try cmap4(a, &.{.{ .start = 0x58, .end = 0x58, .delta = 1 - 0x58 }});
    var tables: std.ArrayList(Table) = .empty;
    try tables.append(a, .{ .tag = "cmap", .body = cm });
    try tables.append(a, .{ .tag = "glyf", .body = glyf.bytes() });
    try tables.append(a, .{ .tag = "head", .body = try head(a, o.upem, o.loc_long) });
    try tables.append(a, .{ .tag = "hhea", .body = try hhea(a, @intCast(n)) });
    try tables.append(a, .{ .tag = "hmtx", .body = try hmtx(a, metrics) });
    try tables.append(a, .{ .tag = "loca", .body = o.loca orelse try loca(a, o.loc_long, offsets) });
    try tables.append(a, .{ .tag = "maxp", .body = try maxp(a, @intCast(n)) });
    if (o.kern) |k| try tables.append(a, .{ .tag = "kern", .body = k });
    return writeSfnt(a, tables.items);
}
