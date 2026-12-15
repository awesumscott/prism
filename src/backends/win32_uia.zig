//! UI Automation providers for prism-drawn islands (design U2, section 5). An island is one HWND whose subtree prism rasterizes
//! itself, so it is a blank window to a screen reader until it answers `WM_GETOBJECT`. Everything the providers say comes from
//! `win32_uia_map.zig` over a `SemanticNodeTable` of the island's projected subtree: there is no second mapping here.
//!
//! One refcounted object type, `Provider`, holds `(island, key)` and resolves the key against the island's CURRENT table on every
//! call; a key no longer present, or an island whose window is gone, answers `UIA_E_ELEMENTNOTAVAILABLE`. No provider is kept per
//! element and none holds the tree (the lifetime problem rendering-projections.md warns of): the only shared state is the
//! `Island`, refcounted separately so a provider UI Automation still holds after the window died is safe to call and release.
//! Key 0 is the island's root: the island composite's own node, which implements the fragment root as well, with the host
//! provider (`UiaHostProviderFromHwnd`) as its link into the window tree. The patterns and `SetFocus` (U3) are further small COM
//! objects over the same `(island, key)`: each call resolves the node, asks the host to act on the live control (`Host.act`, which
//! goes through `win32_uia_act`: prism's own cap-checked verbs and setters, never around them), and answers the outcome as an
//! HRESULT (`E_ACCESSDENIED` for a cap not held, `UIA_E_ELEMENTNOTENABLED` for a disabled control, `UIA_E_NOTSUPPORTED` for
//! nothing to do). Events (U4): while a client listens, `noteSync` rebuilds into a spare table, diffs it against the snapshot and raises focus, property and structure events (`win32_uia_map.raises` decides what; `UiaRaise*` carries it); with none listening a sync only marks the table stale.
//!
//! Threading: the island's thread is made a COM STA once (`win32_com.threadApartment`) and the providers then declare
//! `ProviderOptions_UseComThreading`, so UI Automation calls arrive on that thread; prism is single-threaded and a call on an RPC
//! thread would race the tree. On a host thread already an MTA (a .NET `Main` without `[STAThread]`) the option is left off and
//! UI Automation marshals each call to the window's thread itself (`Island.com_threading`). The refcounts are atomic regardless (a release can come from any thread).

const std = @import("std");
const builtin = @import("builtin");
const prism = @import("prism");
const com = @import("win32_com.zig");
const map = @import("win32_uia_map.zig");
const act = @import("win32_uia_act.zig");
const txt = @import("win32_uia_text.zig");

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
    /// Do `req` to the control whose node key is `key` (its container `parent_key`, 0 for none, and its place `index` among the
    /// container's rows), with the caps the user's own activation presents, then sync the window. `.unsupported` when the control is
    /// no longer there. The island may be gone when this returns: the caller touches nothing of the host afterwards.
    act: *const fn (ctx: *anyopaque, key: u64, parent_key: u64, index: usize, req: Request) act.Outcome,
    /// Move keyboard focus to the control with node key `key`: the ring, and the island's HWND. False when it cannot take focus.
    focus: *const fn (ctx: *anyopaque, key: u64) bool,
    /// Is any UI Automation client listening for events? The island rebuilds and diffs after a sync only while one is: a window nobody
    /// listens to pays nothing per sync. A seam so a test can hold it false while a real client has handlers registered.
    listening: *const fn () bool = clientsListening,
};

pub fn clientsListening() bool {
    return com.UiaClientsAreListening() != 0;
}

/// What a pattern asks of a control (see `win32_uia_act`).
pub const Request = union(enum) {
    invoke,
    toggle,
    expand: bool,
    select,
    set_text: []const u8,
    set_range: f64,
    select_text: struct { lo: usize, hi: usize },
    scroll_text: struct { offset: usize, top: bool },
};

pub fn run(req: Request, t: act.Target, caps: prism.CapSet) act.Outcome {
    return switch (req) {
        .invoke => act.invoke(t, caps),
        .toggle => act.toggle(t, caps),
        .expand => |want| act.expandCollapse(t, want, caps),
        .select => act.select(t, caps),
        .set_text => |text| act.setText(t, text, caps),
        .set_range => |v| act.setRange(t, v, caps),
        .select_text => |r| act.selectText(t, r.lo, r.hi),
        .scroll_text => |r| act.scrollText(t, r.offset, r.top, caps),
    };
}

pub const Island = struct {
    /// The owner's reference plus one per provider.
    refs: std.atomic.Value(u32) = .init(1),
    /// False once the window is gone: every provider answers not-available and the table is freed.
    alive: bool = true,
    hwnd: ?*anyopaque,
    host: Host,
    table: Table,
    /// The table the next eager rebuild goes into; after the swap it holds the previous snapshot, which the events read their old values from.
    spare: Table,
    built: bool = false,
    /// A sync ran since the last build: the next read rebuilds.
    dirty: bool = false,
    /// A sync ran with no client listening, so `table` is not the tree as of the sync before: the first listening sync takes a fresh
    /// baseline and raises nothing (a client hears changes from when it began listening, not the ones it missed).
    silent: bool = false,
    /// Raising is under way: a sync inside it only marks stale.
    raising: bool = false,
    /// Events raised so far (a counter for the tests).
    raised: u32 = 0,
    /// The provider handed to `WM_GETOBJECT`, kept so `disconnect` can name it.
    root: ?*Provider = null,

    /// Whether the providers declare `ProviderOptions_UseComThreading`: only on a thread that is a COM STA. On an MTA host thread
    /// (RPC_E_CHANGED_MODE) the option would put calls on arbitrary RPC threads, racing the UI thread; without it UI Automation
    /// marshals each call to the window's own thread through its message queue.
    com_threading: bool = true,

    pub fn create(hwnd: ?*anyopaque, host: Host) ?*Island {
        const isl = gpa.create(Island) catch return null;
        isl.* = .{ .hwnd = hwnd, .host = host, .com_threading = com.threadApartment().comThreading(), .table = Table.init(gpa), .spare = Table.init(gpa) };
        return isl;
    }

    /// The table, current: built on first use and rebuilt when a sync marked it stale. Null once the window is gone.
    fn current(self: *Island) ?*const Table {
        if (!self.alive) return null;
        if (!self.built or self.dirty) {
            self.built = self.host.build(self.host.ctx, &self.table);
            self.dirty = false;
            self.silent = false;
            if (!self.built) return null;
        }
        return &self.table;
    }

    /// After each `sync`: a table that exists may be stale, so the next read rebuilds. Marking is free; the rebuild is paid only by a
    /// read, unless a client listens: then the island rebuilds now, diffs against the snapshot it had, and raises what changed.
    pub fn noteSync(self: *Island) void {
        if (!self.alive) return;
        if (self.built) self.dirty = true;
        if (self.raising) return;
        if (!self.host.listening()) {
            self.silent = true;
            return;
        }
        self.raiseChanges();
    }

    /// The root provider, made once and kept (the island's own reference, dropped by `disconnect`).
    fn rootProvider(self: *Island) ?*Provider {
        if (self.root == null) self.root = Provider.create(self, 0);
        return self.root;
    }

    /// Rebuild into the spare table, diff it against the snapshot, make it the snapshot, and raise the events the diff implies (design
    /// section 5: focus, property changes, structure changes). The first listening sync only takes the baseline.
    fn raiseChanges(self: *Island) void {
        if (!self.built or self.silent) {
            self.dirty = true;
            _ = self.current();
            return;
        }
        self.raising = true;
        _ = self.refs.fetchAdd(1, .monotonic); // a client's reaction to an event must not free the island under this walk
        defer {
            self.raising = false;
            self.unref();
        }
        if (!self.host.build(self.host.ctx, &self.spare)) return; // `dirty` stays: the next read rebuilds
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var changes: std.ArrayList(prism.node_table.Change) = .empty;
        prism.node_table.diff(a, &self.table, &self.spare, &changes) catch return;
        std.mem.swap(Table, &self.table, &self.spare);
        self.dirty = false;
        if (changes.items.len == 0) return;
        var rs: std.ArrayList(map.Raise) = .empty;
        map.raises(a, &self.spare, &self.table, changes.items, &rs) catch return;
        for (rs.items) |r| {
            if (!self.alive) return;
            self.raiseOne(r);
        }
    }

    /// A provider for node `key` of the current snapshot (null: the island root), as a raise target. The reference is the caller's.
    fn raiseTarget(self: *Island, key: ?u64) ?*Provider {
        var k = key orelse 0;
        if (self.table.first_root) |r| if (self.table.get(r).key == k) {
            k = 0;
        };
        return Provider.create(self, k);
    }

    fn raiseOne(self: *Island, r: map.Raise) void {
        switch (r) {
            .focus => |key| {
                const p = self.raiseTarget(key) orelse return;
                defer _ = p.unref();
                _ = com.UiaRaiseAutomationEvent(&p.simple, map.evt.focus_changed);
            },
            .automation => |e| {
                const p = self.raiseTarget(e.key) orelse return;
                defer _ = p.unref();
                _ = com.UiaRaiseAutomationEvent(&p.simple, e.id);
            },
            .property => |pc| {
                const p = self.raiseTarget(pc.key) orelse return;
                defer _ = p.unref();
                var old = eventVariant(pc.old);
                var new = eventVariant(pc.new);
                defer {
                    clearVariant(&old);
                    clearVariant(&new);
                }
                _ = com.UiaRaiseAutomationPropertyChangedEvent(&p.simple, pc.id, old, new);
            },
            .structure => |sc| {
                const p = self.raiseTarget(sc.provider) orelse return;
                defer _ = p.unref();
                if (sc.child != 0 and map.structure.carriesRuntimeId(sc.kind)) {
                    const rid = runtimeId(sc.child);
                    _ = com.UiaRaiseStructureChangedEvent(&p.simple, sc.kind, &rid, rid.len);
                } else _ = com.UiaRaiseStructureChangedEvent(&p.simple, sc.kind, null, 0);
            },
        }
        self.raised += 1;
    }

    /// `WM_GETOBJECT` (`UiaRootObjectId`): the root provider as `UiaReturnRawElementProvider` answers it.
    pub fn getObject(self: *Island, wparam: usize, lparam: isize) isize {
        if (!self.alive) return 0;
        const root = self.rootProvider() orelse return 0;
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
        self.spare.deinit();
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
    const isl = Thunks("simple").self(this).island;
    out.* = com.ProviderOptions_ServerSideProvider | if (isl.com_threading) com.ProviderOptions_UseComThreading else 0;
    return com.S_OK;
}

fn patternProvider(this: *anyopaque, id: i32, out: *?*anyopaque) callconv(.winapi) HRESULT {
    const p = Thunks("simple").self(this);
    out.* = null;
    const v = p.view() orelse return com.UIA_E_ELEMENTNOTAVAILABLE;
    const pat = std.enums.fromInt(map.Pattern, @as(u32, @bitCast(id))) orelse return com.S_OK;
    var key_buf: [8]u8 = undefined;
    if (!map.properties(v.t, v.e, &key_buf).patterns.contains(pat)) return com.S_OK;
    out.* = newPattern(p, pat) orelse return com.E_OUTOFMEMORY;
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

/// An event value as a VARIANT; text is a BSTR the caller clears with `clearVariant`.
fn eventVariant(v: map.EventValue) com.VARIANT {
    return switch (v) {
        .none => .{},
        .int => |i| com.VARIANT.int(i),
        .boolean => |b| com.VARIANT.boolean(b),
        .real => |f| com.VARIANT.float(f),
        .text => |t| stringProperty(t),
    };
}

fn clearVariant(v: *com.VARIANT) void {
    if (v.vt == com.VT_BSTR) com.freeBstr(v.data.bstr);
    v.* = .{};
}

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

// ── the patterns ────────────────────────────────────────────────────────────────────────────────────
// One small refcounted object per pattern handed out: its interface pointer is the object (the vtable pointer first), it holds a
// reference to the provider it came from and resolves that provider's `(island, key)` on every call, as the provider does.

/// A pattern object: `iface` (a COM interface pointer, a vtable pointer first) is what UI Automation holds, and `patSelf` recovers the
/// object from it by field, never by assuming the layout of this auto-layout struct.
const Pat = struct {
    const Iface = extern struct { vtbl: *const anyopaque };
    iface: Iface,
    refs: std.atomic.Value(u32) = .init(1),
    prov: *Provider,
    iid: *const GUID,
    /// The pattern this object stands for: every call checks the node still offers it.
    pat: map.Pattern,
};

fn newPat(p: *Provider, pat: map.Pattern, iid: *const GUID, vtbl: *const anyopaque) ?*anyopaque {
    const o = gpa.create(Pat) catch return null;
    p.ref();
    o.* = .{ .iface = .{ .vtbl = vtbl }, .prov = p, .iid = iid, .pat = pat };
    return &o.iface;
}

fn patSelf(this: *anyopaque) *Pat {
    const f: *Pat.Iface = @ptrCast(@alignCast(this));
    return @fieldParentPtr("iface", f);
}

fn patQueryInterface(this: *anyopaque, iid: *const GUID, out: *?*anyopaque) callconv(.winapi) HRESULT {
    const o = patSelf(this);
    out.* = null;
    if (!(iid.eql(&com.IID_IUnknown) or iid.eql(o.iid))) return com.E_NOINTERFACE;
    out.* = this;
    _ = o.refs.fetchAdd(1, .monotonic);
    return com.S_OK;
}

fn patAddRef(this: *anyopaque) callconv(.winapi) u32 {
    return patSelf(this).refs.fetchAdd(1, .monotonic) + 1;
}

fn patRelease(this: *anyopaque) callconv(.winapi) u32 {
    const o = patSelf(this);
    const left = o.refs.fetchSub(1, .acq_rel) - 1;
    if (left == 0) {
        _ = o.prov.unref();
        gpa.destroy(o);
    }
    return left;
}

const pat_base = com.IUnknownVtbl{ .QueryInterface = patQueryInterface, .AddRef = patAddRef, .Release = patRelease };

/// The pattern object for `pat` over provider `p`, as the interface pointer UI Automation expects.
fn newPattern(p: *Provider, pat: map.Pattern) ?*anyopaque {
    return switch (pat) {
        .invoke => newPat(p, .invoke, &com.IID_IInvokeProvider, &invoke_vtbl),
        .toggle => newPat(p, .toggle, &com.IID_IToggleProvider, &toggle_vtbl),
        .expand_collapse => newPat(p, .expand_collapse, &com.IID_IExpandCollapseProvider, &expand_vtbl),
        .selection_item => newPat(p, .selection_item, &com.IID_ISelectionItemProvider, &selitem_vtbl),
        .selection => newPat(p, .selection, &com.IID_ISelectionProvider, &selection_vtbl),
        .value => newPat(p, .value, &com.IID_IValueProvider, &value_vtbl),
        .range_value => newPat(p, .range_value, &com.IID_IRangeValueProvider, &range_vtbl),
        .grid => newPat(p, .grid, &com.IID_IGridProvider, &grid_vtbl),
        .grid_item => newPat(p, .grid_item, &com.IID_IGridItemProvider, &griditem_vtbl),
        .table => newPat(p, .table, &com.IID_ITableProvider, &table_vtbl),
        .table_item => newPat(p, .table_item, &com.IID_ITableItemProvider, &tableitem_vtbl),
        .text => newPat(p, .text, &com.IID_ITextProvider, &text_vtbl),
    };
}

const Cur = struct { p: *Provider, v: Provider.View };

/// The node a pattern object stands for, as the island holds it NOW: null when the node is gone or a tomb, or no longer offers this
/// pattern (a verb dropped since the object was handed out), so a stale object refuses instead of acting.
fn curOf(this: *anyopaque) ?Cur {
    const o = patSelf(this);
    const p = o.prov;
    const v = p.view() orelse return null;
    if (v.t.get(v.e).tomb) return null;
    if (!map.patternsOf(v.t, v.e).contains(o.pat)) return null;
    return .{ .p = p, .v = v };
}

/// What a refused pattern call answers: not-available for a node that is gone or a tomb; access-denied for one that still stands but
/// no longer offers this pattern to the viewer (a verb gated behind a cap since, as `uia patterns` pins).
fn refusal(this: *anyopaque) HRESULT {
    const v = patSelf(this).prov.view() orelse return com.UIA_E_ELEMENTNOTAVAILABLE;
    if (v.t.get(v.e).tomb) return com.UIA_E_ELEMENTNOTAVAILABLE;
    return com.E_ACCESSDENIED;
}

fn flag(b: bool) i32 {
    return if (b) 1 else 0;
}

/// The place of `e` among its parent's rows (a synthesized header band is not a row).
fn siblingIndex(t: *const Table, e: Element) usize {
    var it = if (t.get(e).parent) |par| t.children(par) else t.roots();
    var i: usize = 0;
    while (it.next()) |c| {
        if (c == e) return i;
        if (t.get(c).synth == .none) i += 1;
    }
    return 0;
}

/// Run `req` on the node's live control through the host: `act`, answered as an HRESULT.
fn doAct(c: Cur, req: Request) HRESULT {
    const n = c.v.t.get(c.v.e);
    if (n.state.tree.disabled) return com.UIA_E_ELEMENTNOTENABLED;
    const pk: u64 = if (n.parent) |par| c.v.t.get(par).key else 0;
    const idx: usize = map.rowOf(c.v.t, c.v.e) orelse siblingIndex(c.v.t, c.v.e); // a table's row by where it is shown
    const host = c.p.island.host;
    return switch (host.act(host.ctx, n.key, pk, idx, req)) {
        .done => com.S_OK,
        .denied => com.E_ACCESSDENIED,
        .disabled => com.UIA_E_ELEMENTNOTENABLED,
        .unsupported => com.UIA_E_NOTSUPPORTED,
    };
}

fn simpleFor(c: Cur, e: Element) ?*com.IRawElementProviderSimple {
    const q = Provider.create(c.p.island, Provider.keyOf(c.v.t, e)) orelse return null;
    return &q.simple;
}

fn doubleOut(out: *f64, v: f64) HRESULT {
    out.* = v;
    return com.S_OK;
}

// Invoke
fn invokeInvoke(this: *anyopaque) callconv(.winapi) HRESULT {
    const c = curOf(this) orelse return refusal(this);
    return doAct(c, .invoke);
}
const invoke_vtbl = com.IInvokeProvider.Vtbl{ .base = pat_base, .Invoke = invokeInvoke };

// Toggle
fn toggleToggle(this: *anyopaque) callconv(.winapi) HRESULT {
    const c = curOf(this) orelse return refusal(this);
    return doAct(c, .toggle);
}
fn toggleState(this: *anyopaque, out: *i32) callconv(.winapi) HRESULT {
    const c = curOf(this) orelse return refusal(this);
    out.* = if (c.v.t.get(c.v.e).state.tree.checked) com.ToggleState.on else com.ToggleState.off;
    return com.S_OK;
}
const toggle_vtbl = com.IToggleProvider.Vtbl{ .base = pat_base, .Toggle = toggleToggle, .get_ToggleState = toggleState };

// ExpandCollapse
fn expandExpand(this: *anyopaque) callconv(.winapi) HRESULT {
    const c = curOf(this) orelse return refusal(this);
    return doAct(c, .{ .expand = true });
}
fn expandCollapse(this: *anyopaque) callconv(.winapi) HRESULT {
    const c = curOf(this) orelse return refusal(this);
    return doAct(c, .{ .expand = false });
}
fn expandState(this: *anyopaque, out: *i32) callconv(.winapi) HRESULT {
    const c = curOf(this) orelse return refusal(this);
    out.* = if (c.v.t.get(c.v.e).state.tree.expanded) |x| (if (x) com.ExpandCollapseState.expanded else com.ExpandCollapseState.collapsed) else com.ExpandCollapseState.leaf;
    return com.S_OK;
}
const expand_vtbl = com.IExpandCollapseProvider.Vtbl{ .base = pat_base, .Expand = expandExpand, .Collapse = expandCollapse, .get_ExpandCollapseState = expandState };

// SelectionItem: only Select. A single-selection container has no add or remove.
fn selSelect(this: *anyopaque) callconv(.winapi) HRESULT {
    const c = curOf(this) orelse return refusal(this);
    return doAct(c, .select);
}
fn selAdd(this: *anyopaque) callconv(.winapi) HRESULT {
    const c = curOf(this) orelse return refusal(this);
    return if (map.isSelected(c.v.t.get(c.v.e).*)) com.S_OK else doAct(c, .select);
}
fn selRemove(this: *anyopaque) callconv(.winapi) HRESULT {
    const c = curOf(this) orelse return refusal(this);
    return if (map.isSelected(c.v.t.get(c.v.e).*)) com.UIA_E_INVALIDOPERATION else com.S_OK; // a selection that is required cannot be emptied
}
fn selIsSelected(this: *anyopaque, out: *i32) callconv(.winapi) HRESULT {
    const c = curOf(this) orelse return refusal(this);
    out.* = flag(map.isSelected(c.v.t.get(c.v.e).*));
    return com.S_OK;
}
fn selContainer(this: *anyopaque, out: *?*com.IRawElementProviderSimple) callconv(.winapi) HRESULT {
    const c = curOf(this) orelse return refusal(this);
    out.* = null;
    const e = map.selectionContainer(c.v.t, c.v.e) orelse return com.S_OK;
    out.* = simpleFor(c, e) orelse return com.E_OUTOFMEMORY;
    return com.S_OK;
}
const selitem_vtbl = com.ISelectionItemProvider.Vtbl{ .base = pat_base, .Select = selSelect, .AddToSelection = selAdd, .RemoveFromSelection = selRemove, .get_IsSelected = selIsSelected, .get_SelectionContainer = selContainer };

// Selection (the container): the selected items under it
fn collectSelected(c: Cur, e: Element, out: *std.ArrayList(*anyopaque)) std.mem.Allocator.Error!void {
    var it = c.v.t.children(e);
    while (it.next()) |k| {
        const n = c.v.t.get(k);
        if (n.synth != .none) continue;
        var key_buf: [8]u8 = undefined;
        if (map.properties(c.v.t, k, &key_buf).patterns.contains(.selection_item)) {
            if (map.isSelected(n.*)) if (simpleFor(c, k)) |s| try out.append(gpa, s);
        } else try collectSelected(c, k, out); // a tree's rows nest under non-items; an item holds no selectable of its own
    }
}
fn selectionGet(this: *anyopaque, out: *?*com.SAFEARRAY) callconv(.winapi) HRESULT {
    const c = curOf(this) orelse return refusal(this);
    out.* = null;
    var items: std.ArrayList(*anyopaque) = .empty;
    defer {
        for (items.items) |s| _ = @as(*com.IRawElementProviderSimple, @ptrCast(@alignCast(s))).vtbl.base.Release(s); // the array took its own
        items.deinit(gpa);
    }
    collectSelected(c, c.v.e, &items) catch return com.E_OUTOFMEMORY;
    out.* = com.safeArrayOfUnknown(items.items) orelse return com.E_OUTOFMEMORY;
    return com.S_OK;
}
fn selectionMulti(this: *anyopaque, out: *i32) callconv(.winapi) HRESULT {
    _ = curOf(this) orelse return refusal(this);
    out.* = 0;
    return com.S_OK;
}
fn selectionRequired(this: *anyopaque, out: *i32) callconv(.winapi) HRESULT {
    const c = curOf(this) orelse return refusal(this);
    out.* = flag(c.v.t.get(c.v.e).kind == .tab); // a tab control always shows a page
    return com.S_OK;
}
const selection_vtbl = com.ISelectionProvider.Vtbl{ .base = pat_base, .GetSelection = selectionGet, .get_CanSelectMultiple = selectionMulti, .get_IsSelectionRequired = selectionRequired };

// Value
fn valueSet(this: *anyopaque, w: ?[*:0]const u16) callconv(.winapi) HRESULT {
    const c = curOf(this) orelse return refusal(this);
    const src = w orelse return com.E_INVALIDARG;
    if (map.valueReadOnly(c.v.t.get(c.v.e).*)) return com.UIA_E_NOTSUPPORTED;
    const len = std.mem.len(src);
    if (len > 1 << 16) return com.E_INVALIDARG;
    const text = std.unicode.utf16LeToUtf8Alloc(gpa, src[0..len]) catch |e| return if (e == error.OutOfMemory) com.E_OUTOFMEMORY else com.E_INVALIDARG;
    defer gpa.free(text);
    return doAct(c, .{ .set_text = text });
}
fn valueGet(this: *anyopaque, out: *?[*:0]u16) callconv(.winapi) HRESULT {
    const c = curOf(this) orelse return refusal(this);
    var buf: [64]u8 = undefined;
    out.* = com.bstrFromUtf8(map.valueText(c.v.t.get(c.v.e).*, &buf)) orelse return com.E_OUTOFMEMORY;
    return com.S_OK;
}
fn valueReadOnly(this: *anyopaque, out: *i32) callconv(.winapi) HRESULT {
    const c = curOf(this) orelse return refusal(this);
    out.* = flag(map.valueReadOnly(c.v.t.get(c.v.e).*));
    return com.S_OK;
}
const value_vtbl = com.IValueProvider.Vtbl{ .base = pat_base, .SetValue = valueSet, .get_Value = valueGet, .get_IsReadOnly = valueReadOnly };

// RangeValue
fn rangeOf(this: *anyopaque) ?struct { c: Cur, r: map.Range } {
    const c = curOf(this) orelse return null;
    return .{ .c = c, .r = map.rangeOf(c.v.t.get(c.v.e).*) orelse return null };
}
fn rangeSet(this: *anyopaque, v: f64) callconv(.winapi) HRESULT {
    const x = rangeOf(this) orelse return com.UIA_E_ELEMENTNOTAVAILABLE;
    if (x.r.read_only) return com.UIA_E_NOTSUPPORTED;
    if (!std.math.isFinite(v) or v < x.r.min or v > x.r.max) return com.E_INVALIDARG;
    return doAct(x.c, .{ .set_range = v });
}
fn rangeValue(this: *anyopaque, out: *f64) callconv(.winapi) HRESULT {
    const x = rangeOf(this) orelse return com.UIA_E_ELEMENTNOTAVAILABLE;
    return doubleOut(out, x.r.value);
}
fn rangeReadOnly(this: *anyopaque, out: *i32) callconv(.winapi) HRESULT {
    const x = rangeOf(this) orelse return com.UIA_E_ELEMENTNOTAVAILABLE;
    out.* = flag(x.r.read_only);
    return com.S_OK;
}
fn rangeMax(this: *anyopaque, out: *f64) callconv(.winapi) HRESULT {
    const x = rangeOf(this) orelse return com.UIA_E_ELEMENTNOTAVAILABLE;
    return doubleOut(out, x.r.max);
}
fn rangeMin(this: *anyopaque, out: *f64) callconv(.winapi) HRESULT {
    const x = rangeOf(this) orelse return com.UIA_E_ELEMENTNOTAVAILABLE;
    return doubleOut(out, x.r.min);
}
fn rangeLarge(this: *anyopaque, out: *f64) callconv(.winapi) HRESULT {
    const x = rangeOf(this) orelse return com.UIA_E_ELEMENTNOTAVAILABLE;
    return doubleOut(out, @max(x.r.step, (x.r.max - x.r.min) / 10));
}
fn rangeSmall(this: *anyopaque, out: *f64) callconv(.winapi) HRESULT {
    const x = rangeOf(this) orelse return com.UIA_E_ELEMENTNOTAVAILABLE;
    return doubleOut(out, x.r.step);
}
const range_vtbl = com.IRangeValueProvider.Vtbl{ .base = pat_base, .SetValue = rangeSet, .get_Value = rangeValue, .get_IsReadOnly = rangeReadOnly, .get_Maximum = rangeMax, .get_Minimum = rangeMin, .get_LargeChange = rangeLarge, .get_SmallChange = rangeSmall };

// Grid (a DataGrid)
fn gridGetItem(this: *anyopaque, row: i32, col: i32, out: *?*com.IRawElementProviderSimple) callconv(.winapi) HRESULT {
    const c = curOf(this) orelse return refusal(this);
    out.* = null;
    if (row < 0 or col < 0) return com.E_INVALIDARG;
    const e = map.gridItem(c.v.t, c.v.e, @intCast(row), @intCast(col)) orelse return com.E_INVALIDARG;
    out.* = simpleFor(c, e) orelse return com.E_OUTOFMEMORY;
    return com.S_OK;
}
fn gridRows(this: *anyopaque, out: *i32) callconv(.winapi) HRESULT {
    const c = curOf(this) orelse return refusal(this);
    out.* = @intCast(map.gridSize(c.v.t, c.v.e).rows);
    return com.S_OK;
}
fn gridCols(this: *anyopaque, out: *i32) callconv(.winapi) HRESULT {
    const c = curOf(this) orelse return refusal(this);
    out.* = @intCast(map.gridSize(c.v.t, c.v.e).cols);
    return com.S_OK;
}
const grid_vtbl = com.IGridProvider.Vtbl{ .base = pat_base, .GetItem = gridGetItem, .get_RowCount = gridRows, .get_ColumnCount = gridCols };

/// The column header elements `cols` of a table as a SAFEARRAY of providers (empty for none).
fn headerArray(c: Cur, table: Element, only: ?u32, out: *?*com.SAFEARRAY) HRESULT {
    var items: std.ArrayList(*anyopaque) = .empty;
    defer {
        for (items.items) |s| _ = @as(*com.IRawElementProviderSimple, @ptrCast(@alignCast(s))).vtbl.base.Release(s);
        items.deinit(gpa);
    }
    const n_cols = c.v.t.get(table).col_count;
    var col: u32 = 0;
    while (col < n_cols) : (col += 1) {
        if (only) |o| if (o != col) continue;
        const h = map.columnHeader(c.v.t, table, col) orelse continue;
        const s = simpleFor(c, h) orelse return com.E_OUTOFMEMORY;
        items.append(gpa, s) catch return com.E_OUTOFMEMORY;
    }
    out.* = com.safeArrayOfUnknown(items.items) orelse return com.E_OUTOFMEMORY;
    return com.S_OK;
}
fn tableRowHeaders(this: *anyopaque, out: *?*com.SAFEARRAY) callconv(.winapi) HRESULT {
    _ = curOf(this) orelse return refusal(this);
    out.* = com.safeArrayOfUnknown(&.{}) orelse return com.E_OUTOFMEMORY;
    return com.S_OK;
}
fn tableColHeaders(this: *anyopaque, out: *?*com.SAFEARRAY) callconv(.winapi) HRESULT {
    const c = curOf(this) orelse return refusal(this);
    out.* = null;
    return headerArray(c, c.v.e, null, out);
}
fn tableMajor(this: *anyopaque, out: *i32) callconv(.winapi) HRESULT {
    _ = curOf(this) orelse return refusal(this);
    out.* = 0; // row major
    return com.S_OK;
}
const table_vtbl = com.ITableProvider.Vtbl{ .base = pat_base, .GetRowHeaders = tableRowHeaders, .GetColumnHeaders = tableColHeaders, .get_RowOrColumnMajor = tableMajor };

// GridItem / TableItem (a cell)
fn itemRow(this: *anyopaque, out: *i32) callconv(.winapi) HRESULT {
    const c = curOf(this) orelse return refusal(this);
    out.* = @intCast((map.cellOf(c.v.t, c.v.e) orelse return com.UIA_E_NOTSUPPORTED).row);
    return com.S_OK;
}
fn itemCol(this: *anyopaque, out: *i32) callconv(.winapi) HRESULT {
    const c = curOf(this) orelse return refusal(this);
    out.* = @intCast((map.cellOf(c.v.t, c.v.e) orelse return com.UIA_E_NOTSUPPORTED).col);
    return com.S_OK;
}
fn itemSpan(this: *anyopaque, out: *i32) callconv(.winapi) HRESULT {
    _ = curOf(this) orelse return refusal(this);
    out.* = 1;
    return com.S_OK;
}
fn itemGrid(this: *anyopaque, out: *?*com.IRawElementProviderSimple) callconv(.winapi) HRESULT {
    const c = curOf(this) orelse return refusal(this);
    out.* = null;
    const cell = map.cellOf(c.v.t, c.v.e) orelse return com.UIA_E_NOTSUPPORTED;
    out.* = simpleFor(c, cell.table) orelse return com.E_OUTOFMEMORY;
    return com.S_OK;
}
const griditem_vtbl = com.IGridItemProvider.Vtbl{ .base = pat_base, .get_Row = itemRow, .get_Column = itemCol, .get_RowSpan = itemSpan, .get_ColumnSpan = itemSpan, .get_ContainingGrid = itemGrid };

fn itemRowHeaders(this: *anyopaque, out: *?*com.SAFEARRAY) callconv(.winapi) HRESULT {
    _ = curOf(this) orelse return refusal(this);
    out.* = com.safeArrayOfUnknown(&.{}) orelse return com.E_OUTOFMEMORY;
    return com.S_OK;
}
fn itemColHeaders(this: *anyopaque, out: *?*com.SAFEARRAY) callconv(.winapi) HRESULT {
    const c = curOf(this) orelse return refusal(this);
    out.* = null;
    const cell = map.cellOf(c.v.t, c.v.e) orelse return com.UIA_E_NOTSUPPORTED;
    return headerArray(c, cell.table, cell.col, out);
}
const tableitem_vtbl = com.ITableItemProvider.Vtbl{ .base = pat_base, .GetRowHeaderItems = itemRowHeaders, .GetColumnHeaderItems = itemColHeaders };

// ── Text pattern (01M9VPQDG) ─────────────────────────────────────────────────────────────────────────
// The text is the snapshot node's own (`Node.value`, with its caret and anchor): a range is a byte span over it, held with the provider it
// came from and resolved against the island's CURRENT table on every call, clamped to the text as it now is, so a range outlives a rebuild
// and a change the way a UI Automation range of an Edit does. The unit arithmetic is `win32_uia_text`; this is its COM.

const Tx = struct { p: *Provider, t: *const Table, e: Element, n: *const prism.node_table.Node, body: []const u8 };

fn txOf(p: *Provider) ?Tx {
    const v = p.view() orelse return null;
    const n = v.t.get(v.e);
    if (!n.text) return null;
    return .{ .p = p, .t = v.t, .e = v.e, .n = n, .body = n.value };
}

/// The text as the model walks it: the bytes and the control's own screen rows (none: hard lines).
fn txDoc(x: Tx) txt.Doc {
    return .{ .t = x.body, .rows = x.n.rows };
}

fn txFrame(x: Tx) txt.Frame {
    const r = x.n.rect;
    return .{
        .x = @intCast(r.x),
        .y = @intCast(r.y),
        .w = r.w,
        .h = r.h,
        .cell_w = x.t.cell_w,
        .cell_h = x.t.cell_h,
        .view = x.n.view,
        .hview = if (x.n.hview) |v| v else null,
        .caret_glyph = if (x.n.hcaret) |v| v else null,
        .shown = if (x.n.view_rows) |v| v else std.math.maxInt(usize),
        .tail_row = if (x.n.tail_row) |v| v else null,
    };
}

fn txCur(x: Tx) Cur {
    return .{ .p = x.p, .v = .{ .t = x.t, .e = x.e } };
}

const Range = struct {
    iface: com.ITextRangeProvider,
    refs: std.atomic.Value(u32) = .init(1),
    prov: *Provider,
    span: txt.Span,
};

/// A new range over `p`'s text (its reference the caller's); `p` is held.
fn newRange(p: *Provider, sp: txt.Span) ?*com.ITextRangeProvider {
    const r = gpa.create(Range) catch return null;
    p.ref();
    r.* = .{ .iface = .{ .vtbl = &text_range_vtbl }, .refs = .init(1), .prov = p, .span = sp };
    return &r.iface;
}

fn rSelf(this: *anyopaque) *Range {
    const f: *com.ITextRangeProvider = @ptrCast(@alignCast(this));
    return @fieldParentPtr("iface", f);
}

/// A range of ours handed back through the interface, or null for a foreign object.
fn asRange(q: ?*com.ITextRangeProvider) ?*Range {
    const x = q orelse return null;
    if (x.vtbl != &text_range_vtbl) return null;
    return rSelf(x);
}

fn sameNode(a: *Range, b: *Range) bool {
    return a.prov.island == b.prov.island and a.prov.key == b.prov.key;
}

const Rx = struct { r: *Range, x: Tx, sp: txt.Span };

fn rx(this: *anyopaque) ?Rx {
    const r = rSelf(this);
    const x = txOf(r.prov) orelse return null;
    return .{ .r = r, .x = x, .sp = txt.clamp(x.body, r.span) };
}

fn rQueryInterface(this: *anyopaque, iid: *const GUID, out: *?*anyopaque) callconv(.winapi) HRESULT {
    out.* = null;
    if (!(iid.eql(&com.IID_IUnknown) or iid.eql(&com.IID_ITextRangeProvider))) return com.E_NOINTERFACE;
    out.* = this;
    _ = rSelf(this).refs.fetchAdd(1, .monotonic);
    return com.S_OK;
}

fn rAddRef(this: *anyopaque) callconv(.winapi) u32 {
    return rSelf(this).refs.fetchAdd(1, .monotonic) + 1;
}

fn rRelease(this: *anyopaque) callconv(.winapi) u32 {
    const r = rSelf(this);
    const left = r.refs.fetchSub(1, .acq_rel) - 1;
    if (left == 0) {
        _ = r.prov.unref();
        gpa.destroy(r);
    }
    return left;
}

fn rClone(this: *anyopaque, out: *?*com.ITextRangeProvider) callconv(.winapi) HRESULT {
    out.* = null;
    const r = rSelf(this);
    out.* = newRange(r.prov, r.span) orelse return com.E_OUTOFMEMORY;
    return com.S_OK;
}

fn rCompare(this: *anyopaque, other: ?*com.ITextRangeProvider, out: *i32) callconv(.winapi) HRESULT {
    out.* = 0;
    const a = rx(this) orelse return com.UIA_E_ELEMENTNOTAVAILABLE;
    const b = asRange(other) orelse return com.E_INVALIDARG;
    out.* = flag(sameNode(a.r, b) and a.sp.start == txt.clamp(a.x.body, b.span).start and a.sp.end == txt.clamp(a.x.body, b.span).end);
    return com.S_OK;
}

fn endpointOf(sp: txt.Span, which: i32) ?usize {
    return switch (which) {
        0 => sp.start,
        1 => sp.end,
        else => null,
    };
}

fn rCompareEndpoints(this: *anyopaque, ep: i32, other: ?*com.ITextRangeProvider, other_ep: i32, out: *i32) callconv(.winapi) HRESULT {
    out.* = 0;
    const a = rx(this) orelse return com.UIA_E_ELEMENTNOTAVAILABLE;
    const b = asRange(other) orelse return com.E_INVALIDARG;
    if (!sameNode(a.r, b)) return com.E_INVALIDARG;
    const x = endpointOf(a.sp, ep) orelse return com.E_INVALIDARG;
    const y = endpointOf(txt.clamp(a.x.body, b.span), other_ep) orelse return com.E_INVALIDARG;
    out.* = if (x < y) -1 else if (x > y) 1 else 0;
    return com.S_OK;
}

fn rExpand(this: *anyopaque, unit: i32) callconv(.winapi) HRESULT {
    const q = rx(this) orelse return com.UIA_E_ELEMENTNOTAVAILABLE;
    const u = txt.unitOf(unit) orelse return com.E_INVALIDARG;
    q.r.span = txt.expand(txDoc(q.x), q.sp, u);
    return com.S_OK;
}

fn rFindAttribute(this: *anyopaque, id: i32, val: com.VARIANT, backward: i32, out: *?*com.ITextRangeProvider) callconv(.winapi) HRESULT {
    _ = .{ this, id, val, backward };
    out.* = null;
    return com.UIA_E_NOTSUPPORTED;
}

fn rFindText(this: *anyopaque, w: ?[*:0]const u16, backward: i32, ignore_case: i32, out: *?*com.ITextRangeProvider) callconv(.winapi) HRESULT {
    out.* = null;
    const q = rx(this) orelse return com.UIA_E_ELEMENTNOTAVAILABLE;
    const src = w orelse return com.E_INVALIDARG;
    const needle = std.unicode.utf16LeToUtf8Alloc(gpa, src[0..std.mem.len(src)]) catch |e| return if (e == error.OutOfMemory) com.E_OUTOFMEMORY else com.E_INVALIDARG;
    defer gpa.free(needle);
    const at = txt.find(q.x.body[q.sp.start..q.sp.end], needle, backward != 0, ignore_case != 0) orelse return com.S_OK;
    out.* = newRange(q.r.prov, .{ .start = q.sp.start + at, .end = q.sp.start + at + needle.len }) orelse return com.E_OUTOFMEMORY;
    return com.S_OK;
}

const attr_is_read_only = 40015;

fn rAttribute(this: *anyopaque, id: i32, out: *com.VARIANT) callconv(.winapi) HRESULT {
    out.* = .{};
    const q = rx(this) orelse return com.UIA_E_ELEMENTNOTAVAILABLE;
    if (id == attr_is_read_only) {
        out.* = com.VARIANT.boolean(map.valueReadOnly(q.x.n.*));
        return com.S_OK;
    }
    var unk: ?*anyopaque = null; // an attribute this provider does not carry: UI Automation's reserved "not supported" value
    if (com.UiaGetReservedNotSupportedValue(&unk) != com.S_OK) return com.UIA_E_NOTSUPPORTED;
    out.* = .{ .vt = com.VT_UNKNOWN, .data = .{ .ptr = unk } };
    return com.S_OK;
}

fn rBounds(this: *anyopaque, out: *?*com.SAFEARRAY) callconv(.winapi) HRESULT {
    out.* = null;
    const q = rx(this) orelse return com.UIA_E_ELEMENTNOTAVAILABLE;
    var bx: [256]txt.Box = undefined;
    const n = txt.boxes(txDoc(q.x), txFrame(q.x), q.sp, &bx);
    var vals: [256 * 4]f64 = undefined;
    const o = q.r.prov.origin();
    for (bx[0..n], 0..) |b, i| {
        vals[i * 4 + 0] = @floatFromInt(@as(i64, o.x) + b.x);
        vals[i * 4 + 1] = @floatFromInt(@as(i64, o.y) + b.y);
        vals[i * 4 + 2] = @floatFromInt(b.w);
        vals[i * 4 + 3] = @floatFromInt(b.h);
    }
    out.* = com.safeArrayOfDouble(vals[0 .. n * 4]) orelse return com.E_OUTOFMEMORY;
    return com.S_OK;
}

fn rEnclosing(this: *anyopaque, out: *?*com.IRawElementProviderSimple) callconv(.winapi) HRESULT {
    out.* = null;
    const r = rSelf(this);
    if (txOf(r.prov) == null) return com.UIA_E_ELEMENTNOTAVAILABLE;
    const q = Provider.create(r.prov.island, r.prov.key) orelse return com.E_OUTOFMEMORY;
    out.* = &q.simple;
    return com.S_OK;
}

fn rGetText(this: *anyopaque, max: i32, out: *?[*:0]u16) callconv(.winapi) HRESULT {
    out.* = null;
    const q = rx(this) orelse return com.UIA_E_ELEMENTNOTAVAILABLE;
    if (max < -1) return com.E_INVALIDARG;
    out.* = com.bstrFromUtf8(txt.cutUtf16(q.x.body[q.sp.start..q.sp.end], max)) orelse return com.E_OUTOFMEMORY;
    return com.S_OK;
}

fn rMove(this: *anyopaque, unit: i32, count: i32, moved: *i32) callconv(.winapi) HRESULT {
    moved.* = 0;
    const q = rx(this) orelse return com.UIA_E_ELEMENTNOTAVAILABLE;
    const u = txt.unitOf(unit) orelse return com.E_INVALIDARG;
    const m = txt.move(txDoc(q.x), q.sp, u, count);
    q.r.span = m.span;
    moved.* = m.moved;
    return com.S_OK;
}

fn rMoveEndpoint(this: *anyopaque, ep: i32, unit: i32, count: i32, moved: *i32) callconv(.winapi) HRESULT {
    moved.* = 0;
    const q = rx(this) orelse return com.UIA_E_ELEMENTNOTAVAILABLE;
    const u = txt.unitOf(unit) orelse return com.E_INVALIDARG;
    const which: txt.Endpoint = switch (ep) {
        0 => .start,
        1 => .end,
        else => return com.E_INVALIDARG,
    };
    const m = txt.moveEndpoint(txDoc(q.x), q.sp, which, u, count);
    q.r.span = m.span;
    moved.* = m.moved;
    return com.S_OK;
}

fn rMoveEndpointByRange(this: *anyopaque, ep: i32, target: ?*com.ITextRangeProvider, target_ep: i32) callconv(.winapi) HRESULT {
    const q = rx(this) orelse return com.UIA_E_ELEMENTNOTAVAILABLE;
    const t = asRange(target) orelse return com.E_INVALIDARG;
    if (!sameNode(q.r, t)) return com.E_INVALIDARG;
    const to = endpointOf(txt.clamp(q.x.body, t.span), target_ep) orelse return com.E_INVALIDARG;
    var sp = q.sp;
    switch (ep) {
        0 => {
            sp.start = to;
            if (sp.end < to) sp.end = to;
        },
        1 => {
            sp.end = to;
            if (sp.start > to) sp.start = to;
        },
        else => return com.E_INVALIDARG,
    }
    q.r.span = sp;
    return com.S_OK;
}

/// Select: the control's selection and caret become the span (`VTable.semanticSelect`); a control that offers none (a Console's scrollback) says so.
fn rSelect(this: *anyopaque) callconv(.winapi) HRESULT {
    const q = rx(this) orelse return com.UIA_E_ELEMENTNOTAVAILABLE;
    if (!q.x.n.text_sel) return com.UIA_E_NOTSUPPORTED;
    return doAct(txCur(q.x), .{ .select_text = .{ .lo = q.sp.start, .hi = q.sp.end } });
}

/// The selection is one span, set by `Select`: there is nothing to add to or take from it.
fn rAdd(this: *anyopaque) callconv(.winapi) HRESULT {
    return if (rx(this) == null) com.UIA_E_ELEMENTNOTAVAILABLE else com.UIA_E_INVALIDOPERATION;
}

/// ScrollIntoView: a control that scrolls its text (`VTable.semanticScroll`) puts the range's start at the top or the bottom of its view
/// (gated like the other verbs); one that cannot is done when the start is already shown, and otherwise says it cannot.
fn rScroll(this: *anyopaque, top: i32) callconv(.winapi) HRESULT {
    const q = rx(this) orelse return com.UIA_E_ELEMENTNOTAVAILABLE;
    return switch (act.scrollPlan(q.x.n.text_scroll, txt.isShown(txDoc(q.x), txFrame(q.x), q.sp.start))) {
        .act => doAct(txCur(q.x), .{ .scroll_text = .{ .offset = q.sp.start, .top = top != 0 } }),
        .done => com.S_OK,
        .unsupported => com.UIA_E_NOTSUPPORTED,
    };
}

fn rChildren(this: *anyopaque, out: *?*com.SAFEARRAY) callconv(.winapi) HRESULT {
    out.* = null;
    if (rx(this) == null) return com.UIA_E_ELEMENTNOTAVAILABLE;
    out.* = com.safeArrayOfUnknown(&.{}) orelse return com.E_OUTOFMEMORY;
    return com.S_OK;
}

const text_range_vtbl = com.ITextRangeProvider.Vtbl{
    .base = .{ .QueryInterface = rQueryInterface, .AddRef = rAddRef, .Release = rRelease },
    .Clone = rClone,
    .Compare = rCompare,
    .CompareEndpoints = rCompareEndpoints,
    .ExpandToEnclosingUnit = rExpand,
    .FindAttribute = rFindAttribute,
    .FindText = rFindText,
    .GetAttributeValue = rAttribute,
    .GetBoundingRectangles = rBounds,
    .GetEnclosingElement = rEnclosing,
    .GetText = rGetText,
    .Move = rMove,
    .MoveEndpointByUnit = rMoveEndpoint,
    .MoveEndpointByRange = rMoveEndpointByRange,
    .Select = rSelect,
    .AddToSelection = rAdd,
    .RemoveFromSelection = rAdd,
    .ScrollIntoView = rScroll,
    .GetChildren = rChildren,
};

// The pattern itself

fn tPat(this: *anyopaque) ?Tx {
    return txOf(patSelf(this).prov);
}

/// The ranges in `spans` as a SAFEARRAY of range providers (the array holds its own references).
fn rangeArray(p: *Provider, spans: []const txt.Span, out: *?*com.SAFEARRAY) HRESULT {
    var objs: [4]*anyopaque = undefined;
    var n: usize = 0;
    defer for (objs[0..n]) |o| {
        _ = @as(*com.ITextRangeProvider, @ptrCast(@alignCast(o))).vtbl.base.Release(o);
    };
    for (spans[0..@min(spans.len, objs.len)]) |sp| {
        objs[n] = newRange(p, sp) orelse return com.E_OUTOFMEMORY;
        n += 1;
    }
    out.* = com.safeArrayOfUnknown(objs[0..n]) orelse return com.E_OUTOFMEMORY;
    return com.S_OK;
}

fn tSelection(this: *anyopaque, out: *?*com.SAFEARRAY) callconv(.winapi) HRESULT {
    out.* = null;
    const x = tPat(this) orelse return com.UIA_E_ELEMENTNOTAVAILABLE;
    const a: usize = x.n.anchor;
    const c: usize = x.n.caret;
    const sp = txt.Span{ .start = @min(a, c), .end = @max(a, c) };
    return rangeArray(patSelf(this).prov, &.{sp}, out);
}

fn tVisible(this: *anyopaque, out: *?*com.SAFEARRAY) callconv(.winapi) HRESULT {
    out.* = null;
    const x = tPat(this) orelse return com.UIA_E_ELEMENTNOTAVAILABLE;
    var spans: [2]txt.Span = undefined;
    const n = txt.visibleSpans(txDoc(x), txFrame(x), &spans);
    return rangeArray(patSelf(this).prov, spans[0..n], out);
}

fn tFromChild(this: *anyopaque, child: ?*com.IRawElementProviderSimple, out: *?*com.ITextRangeProvider) callconv(.winapi) HRESULT {
    _ = child;
    out.* = null;
    const x = tPat(this) orelse return com.UIA_E_ELEMENTNOTAVAILABLE;
    out.* = newRange(patSelf(this).prov, .{ .start = 0, .end = x.body.len }) orelse return com.E_OUTOFMEMORY; // the text holds no child elements
    return com.S_OK;
}

fn tFromPoint(this: *anyopaque, pt: com.UiaPoint, out: *?*com.ITextRangeProvider) callconv(.winapi) HRESULT {
    out.* = null;
    const x = tPat(this) orelse return com.UIA_E_ELEMENTNOTAVAILABLE;
    if (!std.math.isFinite(pt.x) or !std.math.isFinite(pt.y)) return com.E_INVALIDARG;
    var cp = POINT{ .x = @intFromFloat(std.math.clamp(pt.x, -1e9, 1e9)), .y = @intFromFloat(std.math.clamp(pt.y, -1e9, 1e9)) };
    _ = ScreenToClient(x.p.island.hwnd, &cp);
    const at = txt.offsetAtPoint(txDoc(x), txFrame(x), cp.x, cp.y);
    out.* = newRange(patSelf(this).prov, .{ .start = at, .end = at }) orelse return com.E_OUTOFMEMORY;
    return com.S_OK;
}

fn tDocument(this: *anyopaque, out: *?*com.ITextRangeProvider) callconv(.winapi) HRESULT {
    out.* = null;
    const x = tPat(this) orelse return com.UIA_E_ELEMENTNOTAVAILABLE;
    out.* = newRange(patSelf(this).prov, .{ .start = 0, .end = x.body.len }) orelse return com.E_OUTOFMEMORY;
    return com.S_OK;
}

fn tSupported(this: *anyopaque, out: *i32) callconv(.winapi) HRESULT {
    const x = tPat(this) orelse return com.UIA_E_ELEMENTNOTAVAILABLE;
    out.* = if (x.n.text_caret) com.SupportedTextSelection.single else com.SupportedTextSelection.none;
    return com.S_OK;
}

const text_vtbl = com.ITextProvider.Vtbl{
    .base = pat_base,
    .GetSelection = tSelection,
    .GetVisibleRanges = tVisible,
    .RangeFromChild = tFromChild,
    .RangeFromPoint = tFromPoint,
    .get_DocumentRange = tDocument,
    .get_SupportedTextSelection = tSupported,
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

/// Fragment `SetFocus`: the focus ring moves to the control and the island's window takes the keyboard, as an access key does. A node
/// that is no ring member takes no focus (`UIA_E_NOTSUPPORTED`), a disabled one is not enabled.
fn setFocus(this: *anyopaque) callconv(.winapi) HRESULT {
    const p = Thunks("frag").self(this);
    const v = p.view() orelse return com.UIA_E_ELEMENTNOTAVAILABLE;
    const n = v.t.get(v.e);
    if (n.state.tree.disabled) return com.UIA_E_ELEMENTNOTENABLED;
    if (!n.ring and p.key != 0) return com.UIA_E_NOTSUPPORTED;
    const host = p.island.host;
    return if (host.focus(host.ctx, n.key)) com.S_OK else com.UIA_E_NOTSUPPORTED;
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

/// A two-node fake island: a root group and one checkbox child, which the test then turns into a tomb or strips of its toggle.
const FakeHost = struct {
    var mode: enum { live, tomb, plain_group } = .live;
    var acted: u32 = 0;

    fn build(_: *anyopaque, t: *Table) bool {
        t.begin(null);
        t.nodes.append(t.alloc, .{ .key = 0x1000, .parent = null, .layer = 0, .role = .group, .kind = null, .state = .{}, .verbs = .empty, .rect = .{ .x = 0, .y = 0, .w = 100, .h = 100 } }) catch return false;
        t.first_root = 0;
        t.nodes.append(t.alloc, .{
            .key = 0x1001,
            .parent = 0,
            .layer = 0,
            .role = if (mode == .plain_group) .group else .toggle,
            .kind = if (mode == .plain_group) null else .checkbox,
            .state = .{},
            .verbs = .empty,
            .tomb = mode == .tomb,
            .rect = .{ .x = 0, .y = 0, .w = 50, .h = 20 },
        }) catch return false;
        t.nodes.items[0].first_child = 1;
        t.nodes.items[0].last_child = 1;
        return t.finish();
    }
    fn doit(_: *anyopaque, _: u64, _: u64, _: usize, _: Request) act.Outcome {
        acted += 1;
        return .done;
    }
    fn focus(_: *anyopaque, _: u64) bool {
        return true;
    }
    fn none() bool {
        return false;
    }
};

/// Windows-only provider tests: they need the UI Automation externs, so only the win32-verify binary references
/// this container (`win32.zig`'s test block); a host build of this file never compiles them.
pub const windows_only_tests = struct {
    test "uia: a pattern object held across a change refuses once its node is a tomb or no longer offers the pattern, and nothing runs" {
        var dummy: u8 = 0;
        const isl = Island.create(null, .{ .ctx = &dummy, .build = FakeHost.build, .act = FakeHost.doit, .focus = FakeHost.focus, .listening = FakeHost.none }) orelse return error.OutOfMemory;
        defer isl.unref();
        defer isl.disconnect();
        FakeHost.mode = .live;
        FakeHost.acted = 0;
        const prov = Provider.create(isl, 0x1001) orelse return error.OutOfMemory;
        defer _ = prov.unref();
        const pat = newPattern(prov, .toggle) orelse return error.NoPattern;
        defer _ = patRelease(pat);
        // live: the call acts
        try testing.expectEqual(com.S_OK, toggleToggle(pat));
        try testing.expectEqual(@as(u32, 1), FakeHost.acted);
        // the node becomes a tomb: refused, nothing runs
        FakeHost.mode = .tomb;
        isl.dirty = true;
        try testing.expectEqual(com.UIA_E_ELEMENTNOTAVAILABLE, toggleToggle(pat));
        var st: i32 = 0;
        try testing.expectEqual(com.UIA_E_ELEMENTNOTAVAILABLE, toggleState(pat, &st));
        // the node is the same key but a plain group now: the toggle is gone, the call is denied
        FakeHost.mode = .plain_group;
        isl.dirty = true;
        try testing.expectEqual(com.E_ACCESSDENIED, toggleToggle(pat));
        try testing.expectEqual(@as(u32, 1), FakeHost.acted);
        // and back: the same object works again (the node is live and offers toggle)
        FakeHost.mode = .live;
        isl.dirty = true;
        try testing.expectEqual(com.S_OK, toggleToggle(pat));
        try testing.expectEqual(@as(u32, 2), FakeHost.acted);
    }
};
