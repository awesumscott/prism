//! UI Automation providers for prism-drawn islands (design U2, section 5). An island is one HWND whose subtree prism rasterizes
//! itself, so it is a blank window to a screen reader until it answers `WM_GETOBJECT`. Everything the providers say comes from
//! `win32_uia_map.zig` over a `SemanticNodeTable` of the island's projected subtree: there is no second mapping here.
//!
//! One refcounted object type, `Provider`, holds `(island, key)` and resolves the key against the island's CURRENT table on every
//! call; a key no longer present, or an island whose window is gone, answers `UIA_E_ELEMENTNOTAVAILABLE`. No provider is kept per
//! element and none holds the tree (the lifetime problem rendering-projections.md warns of): the only shared state is the
//! `Island`, refcounted separately so a provider UI Automation still holds after the window died is safe to call and release.
//! Key 0 is the island's root: the island composite's own node, which implements the fragment root as well, with the host
//! provider (`UiaHostProviderFromHwnd`) as its link into the window tree. Patterns, `SetFocus` and events are U3.
//!
//! Threading: the island's thread is a COM STA (`win32_com.initializeApartment`) and the providers declare
//! `ProviderOptions_UseComThreading`, so UI Automation calls arrive on that thread; prism is single-threaded and a call on an RPC
//! thread would race the tree. The refcounts are atomic regardless (a release can come from any thread).

const std = @import("std");
const prism = @import("prism");
const com = @import("win32_com.zig");
const map = @import("win32_uia_map.zig");

const Table = prism.SemanticNodeTable;
const Element = map.Element;
const HRESULT = com.HRESULT;
const GUID = com.GUID;

const POINT = extern struct { x: i32, y: i32 };
const RECT = extern struct { left: i32, top: i32, right: i32, bottom: i32 };
extern "user32" fn ClientToScreen(?*anyopaque, *POINT) callconv(.winapi) i32;
extern "user32" fn ScreenToClient(?*anyopaque, *POINT) callconv(.winapi) i32;
extern "user32" fn GetClientRect(?*anyopaque, *RECT) callconv(.winapi) i32;

const gpa = std.heap.smp_allocator;

/// What the backend gives an island: rebuild its table from the live subtree (inside the island's layout scope, with the
/// window's focus ring and keyboard state). False when the build failed (the table is then not used).
pub const Host = struct {
    ctx: *anyopaque,
    build: *const fn (ctx: *anyopaque, table: *Table) bool,
};

pub const Island = struct {
    /// The owner's reference plus one per provider.
    refs: std.atomic.Value(u32) = .init(1),
    /// False once the window is gone: every provider answers not-available and the table is freed.
    alive: bool = true,
    hwnd: ?*anyopaque,
    host: Host,
    table: Table,
    built: bool = false,
    /// A sync ran since the last build: the next read rebuilds.
    dirty: bool = false,
    /// The provider handed to `WM_GETOBJECT`, kept so `disconnect` can name it.
    root: ?*Provider = null,

    pub fn create(hwnd: ?*anyopaque, host: Host) ?*Island {
        const isl = gpa.create(Island) catch return null;
        isl.* = .{ .hwnd = hwnd, .host = host, .table = Table.init(gpa) };
        return isl;
    }

    /// The table, current: built on first use and rebuilt when a sync marked it stale. Null once the window is gone.
    fn current(self: *Island) ?*const Table {
        if (!self.alive) return null;
        if (!self.built or self.dirty) {
            self.built = self.host.build(self.host.ctx, &self.table);
            self.dirty = false;
            if (!self.built) return null;
        }
        return &self.table;
    }

    /// After each `sync`: a table that exists may be stale, so the next read rebuilds. Marking is free; the rebuild is paid only by a
    /// read. (U3 adds the eager rebuild and snapshot diff for events, which is the part gated on `UiaClientsAreListening`.)
    pub fn noteSync(self: *Island) void {
        if (self.alive and self.built) self.dirty = true;
    }

    /// `WM_GETOBJECT` (`UiaRootObjectId`): the root provider as `UiaReturnRawElementProvider` answers it.
    pub fn getObject(self: *Island, wparam: usize, lparam: isize) isize {
        if (!self.alive) return 0;
        const root = self.root orelse blk: {
            const p = Provider.create(self, 0) orelse return 0;
            self.root = p; // the island's reference, dropped by `disconnect`
            break :blk p;
        };
        return com.UiaReturnRawElementProvider(self.hwnd, wparam, lparam, &root.simple);
    }

    /// The window is going (`WM_DESTROY`, or its entry torn down): hand UI Automation a null provider, disconnect the root one,
    /// free the table. Idempotent. Providers UI Automation still holds answer not-available.
    pub fn disconnect(self: *Island) void {
        if (!self.alive) return;
        self.alive = false;
        _ = com.UiaReturnRawElementProvider(self.hwnd, 0, 0, null);
        if (self.root) |r| {
            self.root = null;
            _ = com.UiaDisconnectProvider(&r.simple);
            _ = r.unref();
        }
        self.table.deinit();
    }

    /// The owner lets go (after `disconnect`); the island is freed with the last provider.
    pub fn drop(self: *Island) void {
        self.disconnect();
        self.unref();
    }

    fn unref(self: *Island) void {
        if (self.refs.fetchSub(1, .acq_rel) == 1) gpa.destroy(self);
    }
};

/// A new root provider (key 0) as its fragment-root interface, the reference the caller's: for a test that calls the provider's
/// own methods. UI Automation reaches the same object through `WM_GETOBJECT`.
pub fn rootFragmentRoot(isl: *Island) ?*com.IRawElementProviderFragmentRoot {
    const p = Provider.create(isl, 0) orelse return null;
    return &p.froot;
}

// ── pure helpers (host-tested) ──────────────────────────────────────────────────────────────────────

fn contains(r: prism.node_table.Rect32, x: i32, y: i32) bool {
    if (r.w == 0 or r.h == 0) return false;
    return x >= r.x and y >= r.y and x < @as(i64, r.x) + r.w and y < @as(i64, r.y) + r.h;
}

/// The deepest node under a point in island pixels, starting at `from` (a node that contains it, or null when it does not): the
/// last child that contains the point wins (later siblings draw over earlier ones), descending until none does.
pub fn hitTest(t: *const Table, from: u32, x: i32, y: i32) ?u32 {
    if (!contains(t.get(from).rect, x, y)) return null;
    var cur = from;
    descend: while (true) {
        var best: ?u32 = null;
        var it = t.children(cur);
        while (it.next()) |c| if (contains(t.get(c).rect, x, y)) {
            best = c;
        };
        if (best) |b| {
            cur = b;
            continue :descend;
        }
        return cur;
    }
}

/// The runtime id of a non-root element: `{ UiaAppendRuntimeId, key low, key high }`, appended to the island window's.
pub fn runtimeId(key: u64) [3]i32 {
    return .{ com.UiaAppendRuntimeId, @bitCast(@as(u32, @truncate(key))), @bitCast(@as(u32, @truncate(key >> 32))) };
}

// ── the provider ────────────────────────────────────────────────────────────────────────────────────

const Provider = struct {
    simple: com.IRawElementProviderSimple,
    frag: com.IRawElementProviderFragment,
    froot: com.IRawElementProviderFragmentRoot,
    refs: std.atomic.Value(u32) = .init(1),
    island: *Island,
    /// 0 for the island root; else `map.elementKey`.
    key: u64,

    fn create(isl: *Island, key: u64) ?*Provider {
        const p = gpa.create(Provider) catch return null;
        _ = isl.refs.fetchAdd(1, .monotonic);
        p.* = .{
            .simple = .{ .vtbl = &simple_vtbl },
            .frag = .{ .vtbl = &frag_vtbl },
            .froot = .{ .vtbl = &froot_vtbl },
            .island = isl,
            .key = key,
        };
        return p;
    }

    fn ref(self: *Provider) void {
        _ = self.refs.fetchAdd(1, .monotonic);
    }

    fn unref(self: *Provider) u32 {
        const left = self.refs.fetchSub(1, .acq_rel) - 1;
        if (left == 0) {
            self.island.unref();
            gpa.destroy(self);
        }
        return left;
    }

    const View = struct { t: *const Table, e: Element };

    /// The element this provider stands for in the island's current table, or null: stale key, no root, or the window is gone.
    fn view(self: *Provider) ?View {
        const t = self.island.current() orelse return null;
        if (self.key == 0) {
            const r = t.first_root orelse return null;
            return .{ .t = t, .e = r };
        }
        const e = map.resolve(t, self.key) orelse return null;
        return .{ .t = t, .e = e };
    }

    fn keyOf(t: *const Table, e: Element) u64 {
        if (t.first_root) |r| if (e == r) return 0;
        return map.elementKey(t, e);
    }

    /// A new provider for `e`, as its fragment interface (the reference is the caller's).
    fn fragmentFor(self: *Provider, t: *const Table, e: Element) ?*com.IRawElementProviderFragment {
        const p = create(self.island, keyOf(t, e)) orelse return null;
        return &p.frag;
    }

    fn origin(self: *Provider) POINT {
        var pt = POINT{ .x = 0, .y = 0 };
        _ = ClientToScreen(self.island.hwnd, &pt);
        return pt;
    }
};

fn Thunks(comptime field: []const u8) type {
    return struct {
        fn self(this: *anyopaque) *Provider {
            const f: *@FieldType(Provider, field) = @ptrCast(@alignCast(this));
            return @fieldParentPtr(field, f);
        }

        fn queryInterface(this: *anyopaque, iid: *const GUID, out: *?*anyopaque) callconv(.winapi) HRESULT {
            const p = self(this);
            out.* = null;
            if (iid.eql(&com.IID_IUnknown) or iid.eql(&com.IID_IRawElementProviderSimple)) {
                out.* = &p.simple;
            } else if (iid.eql(&com.IID_IRawElementProviderFragment)) {
                out.* = &p.frag;
            } else if (iid.eql(&com.IID_IRawElementProviderFragmentRoot) and p.key == 0) {
                out.* = &p.froot;
            } else return com.E_NOINTERFACE;
            p.ref();
            return com.S_OK;
        }

        fn addRef(this: *anyopaque) callconv(.winapi) u32 {
            const p = self(this);
            return p.refs.fetchAdd(1, .monotonic) + 1;
        }

        fn release(this: *anyopaque) callconv(.winapi) u32 {
            return self(this).unref();
        }

        const base = com.IUnknownVtbl{ .QueryInterface = queryInterface, .AddRef = addRef, .Release = release };
    };
}

// ── IRawElementProviderSimple ───────────────────────────────────────────────────────────────────────

fn providerOptions(this: *anyopaque, out: *u32) callconv(.winapi) HRESULT {
    _ = this;
    out.* = com.ProviderOptions_ServerSideProvider | com.ProviderOptions_UseComThreading;
    return com.S_OK;
}

fn patternProvider(this: *anyopaque, id: i32, out: *?*anyopaque) callconv(.winapi) HRESULT {
    _ = this;
    _ = id;
    out.* = null; // the patterns are U3
    return com.S_OK;
}

const prop_bounding_rectangle = 30001;
const prop_control_type = 30003;
const prop_name = 30005;
const prop_access_key = 30007;
const prop_has_keyboard_focus = 30008;
const prop_is_keyboard_focusable = 30009;
const prop_is_enabled = 30010;
const prop_automation_id = 30011;
const prop_is_control_element = 30016;
const prop_is_content_element = 30017;
const prop_is_password = 30019;
const prop_is_offscreen = 30022;
const prop_framework_id = 30024;
const prop_position_in_set = 30152;
const prop_size_of_set = 30153;

fn stringProperty(s: []const u8) com.VARIANT {
    if (s.len == 0) return .{};
    const b = com.bstrFromUtf8(s) orelse return .{};
    return com.VARIANT.string(b);
}

fn propertyValue(this: *anyopaque, id: i32, out: *com.VARIANT) callconv(.winapi) HRESULT {
    const p = Thunks("simple").self(this);
    out.* = .{};
    const v = p.view() orelse return com.UIA_E_ELEMENTNOTAVAILABLE;
    var key_buf: [8]u8 = undefined;
    const props = map.properties(v.t, v.e, &key_buf);
    out.* = switch (id) {
        prop_control_type => com.VARIANT.int(@intCast(@backingInt(props.control_type))),
        prop_name => stringProperty(props.name),
        prop_automation_id => stringProperty(props.automation_id),
        prop_access_key => stringProperty(props.access_key),
        prop_is_enabled => com.VARIANT.boolean(props.is_enabled),
        prop_has_keyboard_focus => com.VARIANT.boolean(props.has_keyboard_focus),
        prop_is_keyboard_focusable => com.VARIANT.boolean(props.is_keyboard_focusable),
        prop_is_password => com.VARIANT.boolean(props.is_password),
        prop_is_offscreen => com.VARIANT.boolean(props.is_offscreen),
        prop_is_control_element, prop_is_content_element => com.VARIANT.boolean(true),
        prop_framework_id => stringProperty("Prism"),
        // a radio's place in its group (across parents); nothing for a node in no set
        prop_position_in_set => if (props.size_of_set == 0) .{} else com.VARIANT.int(@intCast(props.position_in_set)),
        prop_size_of_set => if (props.size_of_set == 0) .{} else com.VARIANT.int(@intCast(props.size_of_set)),
        else => .{}, // not supported here: UI Automation asks the host provider or the default
    };
    return com.S_OK;
}

fn hostProvider(this: *anyopaque, out: *?*com.IRawElementProviderSimple) callconv(.winapi) HRESULT {
    const p = Thunks("simple").self(this);
    out.* = null;
    if (!p.island.alive) return com.UIA_E_ELEMENTNOTAVAILABLE;
    if (p.key != 0) return com.S_OK;
    return com.UiaHostProviderFromHwnd(p.island.hwnd, out);
}

const simple_vtbl = com.IRawElementProviderSimple.Vtbl{
    .base = Thunks("simple").base,
    .get_ProviderOptions = providerOptions,
    .GetPatternProvider = patternProvider,
    .GetPropertyValue = propertyValue,
    .get_HostRawElementProvider = hostProvider,
};

// ── IRawElementProviderFragment ─────────────────────────────────────────────────────────────────────

fn navigate(this: *anyopaque, dir_raw: u32, out: *?*com.IRawElementProviderFragment) callconv(.winapi) HRESULT {
    const p = Thunks("frag").self(this);
    out.* = null;
    const v = p.view() orelse return com.UIA_E_ELEMENTNOTAVAILABLE;
    const dir = std.enums.fromInt(com.NavigateDirection, dir_raw) orelse return com.E_INVALIDARG;
    const is_root = p.key == 0;
    switch (dir) {
        .parent => {
            if (is_root) return com.S_OK; // the host provider's window is the parent
            const pe = map.parentOf(v.t, v.e) orelse return com.S_OK;
            out.* = p.fragmentFor(v.t, pe);
        },
        .first_child, .last_child => {
            var kids: std.ArrayList(Element) = .empty;
            defer kids.deinit(gpa);
            map.childrenOf(gpa, v.t, v.e, &kids) catch return com.E_OUTOFMEMORY;
            if (kids.items.len == 0) return com.S_OK;
            out.* = p.fragmentFor(v.t, if (dir == .first_child) kids.items[0] else kids.items[kids.items.len - 1]);
        },
        .next_sibling, .previous_sibling => {
            if (is_root) return com.S_OK; // the host provider's window has the siblings
            var sibs: std.ArrayList(Element) = .empty;
            defer sibs.deinit(gpa);
            map.childrenOf(gpa, v.t, map.parentOf(v.t, v.e), &sibs) catch return com.E_OUTOFMEMORY;
            for (sibs.items, 0..) |s, i| if (s == v.e) {
                if (dir == .next_sibling) {
                    if (i + 1 < sibs.items.len) out.* = p.fragmentFor(v.t, sibs.items[i + 1]);
                } else if (i > 0) out.* = p.fragmentFor(v.t, sibs.items[i - 1]);
                break;
            };
        },
    }
    return com.S_OK;
}

fn runtimeIdOf(this: *anyopaque, out: *?*com.SAFEARRAY) callconv(.winapi) HRESULT {
    const p = Thunks("frag").self(this);
    out.* = null;
    if (p.view() == null) return com.UIA_E_ELEMENTNOTAVAILABLE;
    if (p.key == 0) return com.S_OK; // the root's id is the host provider's
    out.* = com.safeArrayOfI4(&runtimeId(p.key)) orelse return com.E_OUTOFMEMORY;
    return com.S_OK;
}

fn boundingRectangle(this: *anyopaque, out: *com.UiaRect) callconv(.winapi) HRESULT {
    const p = Thunks("frag").self(this);
    out.* = .{ .left = 0, .top = 0, .width = 0, .height = 0 };
    const v = p.view() orelse return com.UIA_E_ELEMENTNOTAVAILABLE;
    var key_buf: [8]u8 = undefined;
    var r = map.properties(v.t, v.e, &key_buf).rect;
    if (p.key == 0) { // the island's whole client area, not the whole cells the grid holds
        var rc: RECT = .{ .left = 0, .top = 0, .right = 0, .bottom = 0 };
        _ = GetClientRect(p.island.hwnd, &rc);
        r = .{ .x = 0, .y = 0, .w = @intCast(@max(0, rc.right)), .h = @intCast(@max(0, rc.bottom)) };
    }
    if (r.w == 0 or r.h == 0) return com.S_OK;
    const o = p.origin();
    out.* = .{
        .left = @floatFromInt(@as(i64, o.x) + r.x),
        .top = @floatFromInt(@as(i64, o.y) + r.y),
        .width = @floatFromInt(r.w),
        .height = @floatFromInt(r.h),
    };
    return com.S_OK;
}

fn embeddedRoots(this: *anyopaque, out: *?*com.SAFEARRAY) callconv(.winapi) HRESULT {
    _ = this;
    out.* = null;
    return com.S_OK;
}

fn setFocus(this: *anyopaque) callconv(.winapi) HRESULT {
    _ = this;
    return com.UIA_E_NOTSUPPORTED; // U3
}

fn fragmentRoot(this: *anyopaque, out: *?*com.IRawElementProviderFragmentRoot) callconv(.winapi) HRESULT {
    const p = Thunks("frag").self(this);
    out.* = null;
    if (p.view() == null) return com.UIA_E_ELEMENTNOTAVAILABLE;
    const r = Provider.create(p.island, 0) orelse return com.E_OUTOFMEMORY;
    out.* = &r.froot;
    return com.S_OK;
}

const frag_vtbl = com.IRawElementProviderFragment.Vtbl{
    .base = Thunks("frag").base,
    .Navigate = navigate,
    .GetRuntimeId = runtimeIdOf,
    .get_BoundingRectangle = boundingRectangle,
    .GetEmbeddedFragmentRoots = embeddedRoots,
    .SetFocus = setFocus,
    .get_FragmentRoot = fragmentRoot,
};

// ── IRawElementProviderFragmentRoot ─────────────────────────────────────────────────────────────────

fn providerFromPoint(this: *anyopaque, sx: f64, sy: f64, out: *?*com.IRawElementProviderFragment) callconv(.winapi) HRESULT {
    const p = Thunks("froot").self(this);
    out.* = null;
    const v = p.view() orelse return com.UIA_E_ELEMENTNOTAVAILABLE;
    const root = v.t.first_root orelse return com.S_OK;
    if (!std.math.isFinite(sx) or !std.math.isFinite(sy) or @abs(sx) > 1e9 or @abs(sy) > 1e9) return com.S_OK;
    var pt = POINT{ .x = @intFromFloat(@floor(sx)), .y = @intFromFloat(@floor(sy)) };
    _ = ScreenToClient(p.island.hwnd, &pt);
    // The root's rect is the grid; a point in the partial edge cell is still the island's.
    const hit = hitTest(v.t, root, pt.x, pt.y) orelse return com.S_OK;
    out.* = p.fragmentFor(v.t, hit);
    return com.S_OK;
}

fn focusedProvider(this: *anyopaque, out: *?*com.IRawElementProviderFragment) callconv(.winapi) HRESULT {
    const p = Thunks("froot").self(this);
    out.* = null;
    const v = p.view() orelse return com.UIA_E_ELEMENTNOTAVAILABLE;
    const f = v.t.focused() orelse return com.S_OK;
    out.* = p.fragmentFor(v.t, f);
    return com.S_OK;
}

const froot_vtbl = com.IRawElementProviderFragmentRoot.Vtbl{
    .base = Thunks("froot").base,
    .ElementProviderFromPoint = providerFromPoint,
    .GetFocus = focusedProvider,
};

// ── tests ───────────────────────────────────────────────────────────────────────────────────────────

const testing = std.testing;

/// A table of hand-placed nodes: parent index, rect (x, y, w, h).
fn fakeTable(t: *Table, spec: []const struct { ?u32, u32, u32, u32, u32 }) !void {
    t.begin(null);
    for (spec, 0..) |s, i| {
        try t.nodes.append(t.alloc, .{
            .key = 0x1000 + i,
            .parent = s[0],
            .layer = 0,
            .role = .group,
            .kind = null,
            .state = .{},
            .verbs = .empty,
            .rect = .{ .x = s[1], .y = s[2], .w = s[3], .h = s[4] },
        });
        const idx: u32 = @intCast(i);
        if (s[0]) |par| {
            if (t.nodes.items[par].last_child) |l| t.nodes.items[l].next_sibling = idx else t.nodes.items[par].first_child = idx;
            t.nodes.items[par].last_child = idx;
        } else t.first_root = idx;
    }
    try testing.expect(t.finish());
}

test "uia: hitTest descends to the deepest node, later siblings win, outside is nothing" {
    var t = Table.init(testing.allocator);
    defer t.deinit();
    try fakeTable(&t, &.{
        .{ null, 0, 0, 100, 100 }, // 0 root
        .{ 0, 0, 0, 100, 50 }, // 1 top half
        .{ 1, 10, 10, 20, 20 }, // 2 inside 1
        .{ 0, 0, 50, 100, 50 }, // 3 bottom half
        .{ 0, 0, 0, 40, 40 }, // 4 overlaps 1 and 2, drawn later
    });
    try testing.expectEqual(@as(?u32, 4), hitTest(&t, 0, 15, 15));
    try testing.expectEqual(@as(?u32, 1), hitTest(&t, 0, 60, 10));
    try testing.expectEqual(@as(?u32, 3), hitTest(&t, 0, 5, 90));
    try testing.expectEqual(@as(?u32, 3), hitTest(&t, 0, 99, 99));
    try testing.expectEqual(@as(?u32, null), hitTest(&t, 0, 100, 5));
    try testing.expectEqual(@as(?u32, null), hitTest(&t, 0, -1, 5));
}

test "uia: a runtime id is the append marker then the key's halves, and differs per key" {
    const a = runtimeId(0x0000_0002_0000_0001);
    try testing.expectEqual(@as(i32, 3), a[0]);
    try testing.expectEqual(@as(i32, 1), a[1]);
    try testing.expectEqual(@as(i32, 2), a[2]);
    const b = runtimeId(0xFFFF_FFFF_8000_0000);
    try testing.expectEqual(@as(i32, std.math.minInt(i32)), b[1]);
    try testing.expectEqual(@as(i32, -1), b[2]);
}
