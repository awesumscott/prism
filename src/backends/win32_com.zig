//! COM by hand for the UI Automation provider (design U2, section 5): the HRESULTs, GUIDs, `VARIANT`, `BSTR`, `SAFEARRAY`
//! and the vtables of the three provider interfaces, plus the few client-side vtables the real-Windows tests call UI
//! Automation itself through. No `std.os.windows` COM: raw externs like the rest of the backend. The layouts are x64
//! (the only Windows target); a table of comptime checks at the foot pins them to the headers' slot orders. The externs
//! are declared, never referenced, off Windows, so a host build compiles this file and runs those checks.

const std = @import("std");
const wide = @import("win32_wide.zig");

pub const HRESULT = i32;
pub const S_OK: HRESULT = 0;
pub const S_FALSE: HRESULT = 1;
pub const E_NOINTERFACE: HRESULT = @bitCast(@as(u32, 0x80004002));
pub const E_POINTER: HRESULT = @bitCast(@as(u32, 0x80004003));
pub const E_FAIL: HRESULT = @bitCast(@as(u32, 0x80004005));
pub const E_INVALIDARG: HRESULT = @bitCast(@as(u32, 0x80070057));
pub const E_OUTOFMEMORY: HRESULT = @bitCast(@as(u32, 0x8007000E));
pub const UIA_E_ELEMENTNOTAVAILABLE: HRESULT = @bitCast(@as(u32, 0x80040201));
pub const UIA_E_NOTSUPPORTED: HRESULT = @bitCast(@as(u32, 0x80040204));

pub const GUID = extern struct {
    d1: u32,
    d2: u16,
    d3: u16,
    d4: [8]u8,

    pub fn eql(a: *const GUID, b: *const GUID) bool {
        return std.mem.eql(u8, std.mem.asBytes(a), std.mem.asBytes(b));
    }
};

/// A GUID from its registry text, `"d6dd68d1-86fd-4332-8666-9abedea2d24c"`, at compile time.
pub fn guid(comptime s: []const u8) GUID {
    comptime {
        if (s.len != 36) @compileError("guid: expected 36 characters");
        var g: GUID = undefined;
        g.d1 = std.fmt.parseInt(u32, s[0..8], 16) catch @compileError("guid: bad hex");
        g.d2 = std.fmt.parseInt(u16, s[9..13], 16) catch @compileError("guid: bad hex");
        g.d3 = std.fmt.parseInt(u16, s[14..18], 16) catch @compileError("guid: bad hex");
        const tail = s[19..23] ++ s[24..36];
        for (0..8) |i| g.d4[i] = std.fmt.parseInt(u8, tail[i * 2 ..][0..2], 16) catch @compileError("guid: bad hex");
        return g;
    }
}

pub const IID_IUnknown = guid("00000000-0000-0000-c000-000000000046");
pub const IID_IRawElementProviderSimple = guid("d6dd68d1-86fd-4332-8666-9abedea2d24c");
pub const IID_IRawElementProviderFragment = guid("f7063da8-8359-439c-9297-bbc5299a7d87");
pub const IID_IRawElementProviderFragmentRoot = guid("620ce2a5-ab8f-40a9-86cb-de3c75599b58");
pub const CLSID_CUIAutomation = guid("ff48dba4-60ef-4201-aa87-54103eef594e");
pub const IID_IUIAutomation = guid("30cbe57d-d9d0-452a-ab13-7ac5ac4825ee");

// ── VARIANT, BSTR, SAFEARRAY ────────────────────────────────────────────────────────────────────────

pub const VT_EMPTY: u16 = 0;
pub const VT_I4: u16 = 3;
pub const VT_BSTR: u16 = 8;
pub const VT_BOOL: u16 = 11;
pub const VT_R8: u16 = 5;
pub const VARIANT_TRUE: i16 = -1;
pub const VARIANT_FALSE: i16 = 0;

pub const VARIANT = extern struct {
    vt: u16 = VT_EMPTY,
    r1: u16 = 0,
    r2: u16 = 0,
    r3: u16 = 0,
    data: extern union {
        l: i32,
        b: i16,
        bstr: ?[*:0]u16,
        ptr: ?*anyopaque,
        raw: [2]usize,
    } = .{ .raw = .{ 0, 0 } },

    pub fn int(v: i32) VARIANT {
        return .{ .vt = VT_I4, .data = .{ .l = v } };
    }
    pub fn boolean(v: bool) VARIANT {
        return .{ .vt = VT_BOOL, .data = .{ .b = if (v) VARIANT_TRUE else VARIANT_FALSE } };
    }
    pub fn string(b: [*:0]u16) VARIANT {
        return .{ .vt = VT_BSTR, .data = .{ .bstr = b } };
    }
};

pub const SAFEARRAY = opaque {};

extern "oleaut32" fn SysAllocStringLen(?[*]const u16, c_uint) callconv(.winapi) ?[*:0]u16;
extern "oleaut32" fn SysFreeString(?[*:0]u16) callconv(.winapi) void;
extern "oleaut32" fn SysStringLen(?[*:0]const u16) callconv(.winapi) c_uint;
extern "oleaut32" fn SafeArrayCreateVector(u16, i32, c_uint) callconv(.winapi) ?*SAFEARRAY;
extern "oleaut32" fn SafeArrayAccessData(*SAFEARRAY, *?*anyopaque) callconv(.winapi) HRESULT;
extern "oleaut32" fn SafeArrayUnaccessData(*SAFEARRAY) callconv(.winapi) HRESULT;
extern "oleaut32" fn SafeArrayDestroy(*SAFEARRAY) callconv(.winapi) HRESULT;
extern "ole32" fn CoInitializeEx(?*anyopaque, u32) callconv(.winapi) HRESULT;
extern "ole32" fn CoUninitialize() callconv(.winapi) void;
extern "ole32" fn CoCreateInstance(*const GUID, ?*anyopaque, u32, *const GUID, *?*anyopaque) callconv(.winapi) HRESULT;

pub const COINIT_APARTMENTTHREADED: u32 = 0x2;
pub const CLSCTX_INPROC_SERVER: u32 = 0x1;

/// `CoInitializeEx` for an STA. True when this call must be balanced by `uninitialize` (S_OK or S_FALSE: already initialized
/// the same way); false when the thread is already in another apartment model (`RPC_E_CHANGED_MODE`), which stays as it is.
pub fn initializeApartment() bool {
    const hr = CoInitializeEx(null, COINIT_APARTMENTTHREADED);
    return hr == S_OK or hr == S_FALSE;
}

pub fn uninitialize() void {
    CoUninitialize();
}

pub fn createInstance(clsid: *const GUID, iid: *const GUID) ?*anyopaque {
    var out: ?*anyopaque = null;
    if (CoCreateInstance(clsid, null, CLSCTX_INPROC_SERVER, iid, &out) != S_OK) return null;
    return out;
}

/// A BSTR holding `utf8`, or null for an allocation failure or invalid UTF-8. Free with `freeBstr`.
pub fn bstrFromUtf8(utf8: []const u8) ?[*:0]u16 {
    var stack: [256]u16 = undefined;
    const w = wide.Wide.init(&stack, utf8, std.heap.smp_allocator) catch return null;
    defer w.deinit(std.heap.smp_allocator);
    return SysAllocStringLen(w.z.ptr, @intCast(w.z.len));
}

pub fn freeBstr(b: ?[*:0]u16) void {
    SysFreeString(b);
}

/// A BSTR as UTF-8 in `buf` (truncated on overflow), for a test comparing what UI Automation returned.
pub fn bstrToUtf8(b: ?[*:0]const u16, buf: []u8) []const u8 {
    const p = b orelse return buf[0..0];
    const n = SysStringLen(p);
    var out: usize = 0;
    var it = std.unicode.Utf16LeIterator.init(p[0..n]);
    while (it.nextCodepoint() catch null) |cp| {
        var tmp: [4]u8 = undefined;
        const k = std.unicode.utf8Encode(cp, &tmp) catch break;
        if (out + k > buf.len) break;
        @memcpy(buf[out..][0..k], tmp[0..k]);
        out += k;
    }
    return buf[0..out];
}

/// A one-dimensional SAFEARRAY of `VT_I4` holding `vals` (a UI Automation runtime id), or null on failure.
pub fn safeArrayOfI4(vals: []const i32) ?*SAFEARRAY {
    const sa = SafeArrayCreateVector(VT_I4, 0, @intCast(vals.len)) orelse return null;
    var data: ?*anyopaque = null;
    if (SafeArrayAccessData(sa, &data) != S_OK or data == null) {
        _ = SafeArrayDestroy(sa);
        return null;
    }
    const dst: [*]i32 = @ptrCast(@alignCast(data.?));
    @memcpy(dst[0..vals.len], vals);
    _ = SafeArrayUnaccessData(sa);
    return sa;
}

// ── the provider interfaces (uiautomationcore.h): a vtable per interface, `*anyopaque` as `This` ─────────────

pub const UiaRect = extern struct { left: f64, top: f64, width: f64, height: f64 };

pub const ProviderOptions_ServerSideProvider: u32 = 0x2;
pub const ProviderOptions_UseComThreading: u32 = 0x20;

pub const NavigateDirection = enum(u32) { parent = 0, next_sibling = 1, previous_sibling = 2, first_child = 3, last_child = 4 };

pub const IUnknownVtbl = extern struct {
    QueryInterface: *const fn (*anyopaque, *const GUID, *?*anyopaque) callconv(.winapi) HRESULT,
    AddRef: *const fn (*anyopaque) callconv(.winapi) u32,
    Release: *const fn (*anyopaque) callconv(.winapi) u32,
};

pub const IRawElementProviderSimple = extern struct {
    vtbl: *const Vtbl,
    pub const Vtbl = extern struct {
        base: IUnknownVtbl,
        get_ProviderOptions: *const fn (*anyopaque, *u32) callconv(.winapi) HRESULT,
        GetPatternProvider: *const fn (*anyopaque, i32, *?*anyopaque) callconv(.winapi) HRESULT,
        GetPropertyValue: *const fn (*anyopaque, i32, *VARIANT) callconv(.winapi) HRESULT,
        get_HostRawElementProvider: *const fn (*anyopaque, *?*IRawElementProviderSimple) callconv(.winapi) HRESULT,
    };
};

pub const IRawElementProviderFragment = extern struct {
    vtbl: *const Vtbl,
    pub const Vtbl = extern struct {
        base: IUnknownVtbl,
        Navigate: *const fn (*anyopaque, u32, *?*IRawElementProviderFragment) callconv(.winapi) HRESULT,
        GetRuntimeId: *const fn (*anyopaque, *?*SAFEARRAY) callconv(.winapi) HRESULT,
        get_BoundingRectangle: *const fn (*anyopaque, *UiaRect) callconv(.winapi) HRESULT,
        GetEmbeddedFragmentRoots: *const fn (*anyopaque, *?*SAFEARRAY) callconv(.winapi) HRESULT,
        SetFocus: *const fn (*anyopaque) callconv(.winapi) HRESULT,
        get_FragmentRoot: *const fn (*anyopaque, *?*IRawElementProviderFragmentRoot) callconv(.winapi) HRESULT,
    };
};

pub const IRawElementProviderFragmentRoot = extern struct {
    vtbl: *const Vtbl,
    pub const Vtbl = extern struct {
        base: IUnknownVtbl,
        ElementProviderFromPoint: *const fn (*anyopaque, f64, f64, *?*IRawElementProviderFragment) callconv(.winapi) HRESULT,
        GetFocus: *const fn (*anyopaque, *?*IRawElementProviderFragment) callconv(.winapi) HRESULT,
    };
};

// ── uiautomationcore.dll (uiautomationcoreapi.h) ─────────────────────────────────────────────────────

pub const UiaRootObjectId: i32 = -25;
pub const UiaAppendRuntimeId: i32 = 3;

pub extern "uiautomationcore" fn UiaReturnRawElementProvider(?*anyopaque, usize, isize, ?*IRawElementProviderSimple) callconv(.winapi) isize;
pub extern "uiautomationcore" fn UiaHostProviderFromHwnd(?*anyopaque, *?*IRawElementProviderSimple) callconv(.winapi) HRESULT;
pub extern "uiautomationcore" fn UiaDisconnectProvider(?*IRawElementProviderSimple) callconv(.winapi) HRESULT;
pub extern "uiautomationcore" fn UiaClientsAreListening() callconv(.winapi) i32;

// ── the client side (UIAutomationClient.h), only as far as the real-Windows tests walk the tree ──────────
// Slots the tests do not call are `Slot` pads, so a field's position is its header position (checked below).

const Slot = ?*const anyopaque;

pub const IUIAutomationElement = extern struct {
    vtbl: *const Vtbl,
    pub const Vtbl = extern struct {
        base: IUnknownVtbl,
        _p1a: [7]Slot, // SetFocus .. BuildUpdatedCache
        GetCurrentPropertyValue: *const fn (*anyopaque, i32, *VARIANT) callconv(.winapi) HRESULT,
        _p1b: [10]Slot, // GetCurrentPropertyValueEx .. get_CurrentProcessId
        get_CurrentControlType: *const fn (*anyopaque, *i32) callconv(.winapi) HRESULT,
        _p2: [1]Slot,
        get_CurrentName: *const fn (*anyopaque, *?[*:0]u16) callconv(.winapi) HRESULT,
        _p3: [1]Slot,
        get_CurrentAccessKey: *const fn (*anyopaque, *?[*:0]u16) callconv(.winapi) HRESULT,
        get_CurrentHasKeyboardFocus: *const fn (*anyopaque, *i32) callconv(.winapi) HRESULT,
        _p4: [1]Slot,
        get_CurrentIsEnabled: *const fn (*anyopaque, *i32) callconv(.winapi) HRESULT,
        get_CurrentAutomationId: *const fn (*anyopaque, *?[*:0]u16) callconv(.winapi) HRESULT,
        _p5: [5]Slot, // ClassName .. IsContentElement
        get_CurrentIsPassword: *const fn (*anyopaque, *i32) callconv(.winapi) HRESULT,
        _p6: [2]Slot,
        get_CurrentIsOffscreen: *const fn (*anyopaque, *i32) callconv(.winapi) HRESULT,
        _p7: [4]Slot,
        get_CurrentBoundingRectangle: *const fn (*anyopaque, *Rect) callconv(.winapi) HRESULT,
    };
};

pub const Rect = extern struct { left: i32, top: i32, right: i32, bottom: i32 };
pub const Point = extern struct { x: i32, y: i32 };

pub const IUIAutomationTreeWalker = extern struct {
    vtbl: *const Vtbl,
    pub const Vtbl = extern struct {
        base: IUnknownVtbl,
        GetParentElement: *const fn (*anyopaque, *anyopaque, *?*IUIAutomationElement) callconv(.winapi) HRESULT,
        GetFirstChildElement: *const fn (*anyopaque, *anyopaque, *?*IUIAutomationElement) callconv(.winapi) HRESULT,
        GetLastChildElement: *const fn (*anyopaque, *anyopaque, *?*IUIAutomationElement) callconv(.winapi) HRESULT,
        GetNextSiblingElement: *const fn (*anyopaque, *anyopaque, *?*IUIAutomationElement) callconv(.winapi) HRESULT,
        GetPreviousSiblingElement: *const fn (*anyopaque, *anyopaque, *?*IUIAutomationElement) callconv(.winapi) HRESULT,
    };
};

pub const IUIAutomation = extern struct {
    vtbl: *const Vtbl,
    pub const Vtbl = extern struct {
        base: IUnknownVtbl,
        _p1: [3]Slot, // CompareElements, CompareRuntimeIds, GetRootElement
        ElementFromHandle: *const fn (*anyopaque, ?*anyopaque, *?*IUIAutomationElement) callconv(.winapi) HRESULT,
        ElementFromPoint: *const fn (*anyopaque, Point, *?*IUIAutomationElement) callconv(.winapi) HRESULT,
        GetFocusedElement: *const fn (*anyopaque, *?*IUIAutomationElement) callconv(.winapi) HRESULT,
        _p2: [5]Slot, // the BuildCache forms, CreateTreeWalker
        get_ControlViewWalker: *const fn (*anyopaque, *?*IUIAutomationTreeWalker) callconv(.winapi) HRESULT,
    };
};

pub fn release(p: anytype) void {
    _ = p.vtbl.base.Release(@ptrCast(p));
}

// ── layout checks: the headers' slot orders (1-based slot n sits at byte 8 * (n - 1) of the vtable) ────────

comptime {
    const V = IUIAutomation.Vtbl;
    const E = IUIAutomationElement.Vtbl;
    const T = IUIAutomationTreeWalker.Vtbl;
    const slot = struct {
        fn at(comptime Vt: type, comptime name: []const u8) usize {
            return @offsetOf(Vt, name) / @sizeOf(usize) + 1;
        }
    }.at;
    // IUIAutomation: ElementFromHandle 7, ElementFromPoint 8, GetFocusedElement 9, get_ControlViewWalker 15.
    std.debug.assert(slot(V, "ElementFromHandle") == 7 and slot(V, "ElementFromPoint") == 8 and slot(V, "GetFocusedElement") == 9);
    std.debug.assert(slot(V, "get_ControlViewWalker") == 15);
    // IUIAutomationElement: ControlType 22, Name 24, AccessKey 26, HasKeyboardFocus 27, IsEnabled 29, AutomationId 30,
    // IsPassword 36, IsOffscreen 39, BoundingRectangle 44.
    std.debug.assert(slot(E, "GetCurrentPropertyValue") == 11 and slot(E, "get_CurrentControlType") == 22 and slot(E, "get_CurrentName") == 24 and slot(E, "get_CurrentAccessKey") == 26);
    std.debug.assert(slot(E, "get_CurrentHasKeyboardFocus") == 27 and slot(E, "get_CurrentIsEnabled") == 29 and slot(E, "get_CurrentAutomationId") == 30);
    std.debug.assert(slot(E, "get_CurrentIsPassword") == 36 and slot(E, "get_CurrentIsOffscreen") == 39 and slot(E, "get_CurrentBoundingRectangle") == 44);
    // IUIAutomationTreeWalker: Parent 4, FirstChild 5, LastChild 6, NextSibling 7, PreviousSibling 8.
    std.debug.assert(slot(T, "GetParentElement") == 4 and slot(T, "GetFirstChildElement") == 5 and slot(T, "GetPreviousSiblingElement") == 8);
    // Provider vtables: IUnknown's three, then the interface's own in header order.
    std.debug.assert(slot(IRawElementProviderSimple.Vtbl, "get_HostRawElementProvider") == 7);
    std.debug.assert(slot(IRawElementProviderFragment.Vtbl, "get_FragmentRoot") == 9 and slot(IRawElementProviderFragment.Vtbl, "Navigate") == 4);
    std.debug.assert(slot(IRawElementProviderFragmentRoot.Vtbl, "GetFocus") == 5);
}

const testing = std.testing;

test "com: guid parses the registry text into the header's fields" {
    const g = IID_IRawElementProviderSimple;
    try testing.expectEqual(@as(u32, 0xd6dd68d1), g.d1);
    try testing.expectEqual(@as(u16, 0x86fd), g.d2);
    try testing.expectEqual(@as(u16, 0x4332), g.d3);
    try testing.expectEqualSlices(u8, &.{ 0x86, 0x66, 0x9a, 0xbe, 0xde, 0xa2, 0xd2, 0x4c }, &g.d4);
    try testing.expect(g.eql(&IID_IRawElementProviderSimple));
    try testing.expect(!g.eql(&IID_IRawElementProviderFragment));
}

test "com: VARIANT is the x64 24 bytes, its payload at 8, and the constructors fill vt and payload" {
    try testing.expectEqual(@as(usize, 24), @sizeOf(VARIANT));
    try testing.expectEqual(@as(usize, 8), @offsetOf(VARIANT, "data"));
    try testing.expectEqual(@as(usize, 32), @sizeOf(UiaRect));
    const i = VARIANT.int(50000);
    try testing.expectEqual(VT_I4, i.vt);
    try testing.expectEqual(@as(i32, 50000), i.data.l);
    const b = VARIANT.boolean(true);
    try testing.expectEqual(VT_BOOL, b.vt);
    try testing.expectEqual(@as(i16, -1), b.data.b);
    try testing.expectEqual(VT_EMPTY, (VARIANT{}).vt);
}
