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
pub const UIA_E_ELEMENTNOTENABLED: HRESULT = @bitCast(@as(u32, 0x80040200));
pub const E_ACCESSDENIED: HRESULT = @bitCast(@as(u32, 0x80070005));
pub const UIA_E_INVALIDOPERATION: HRESULT = @bitCast(@as(u32, 0x80131509));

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
pub const IID_IInvokeProvider = guid("54fcb24b-e18e-47a2-b4d3-eccbe77599a2");
pub const IID_IToggleProvider = guid("56d00bd0-c4f4-433c-a836-1a52a57e0892");
pub const IID_IExpandCollapseProvider = guid("d847d3a5-cab0-4a98-8c32-ecb45c59ad24");
pub const IID_ISelectionItemProvider = guid("2acad808-b2d4-452d-a407-91ff1ad167b2");
pub const IID_ISelectionProvider = guid("fb8b03af-3bdf-48d4-bd36-1a65793be168");
pub const IID_IValueProvider = guid("c7935180-6fb3-4201-b174-7df73adbf64a");
pub const IID_IRangeValueProvider = guid("36dc7aef-33e6-4691-afe1-2be7274b3d33");
pub const IID_IGridProvider = guid("b17d6187-0907-464b-a168-0ef17a1572b1");
pub const IID_ITableProvider = guid("9c860395-97b3-490a-b52a-858cc22af166");
pub const IID_IGridItemProvider = guid("d02541f1-fb81-4d64-ae32-f520f8a6dbd1");
pub const IID_ITableItemProvider = guid("b9734fa6-771f-4d78-9c90-2517999349cd");
pub const CLSID_CUIAutomation = guid("ff48dba4-60ef-4201-aa87-54103eef594e");
pub const IID_IUIAutomation = guid("30cbe57d-d9d0-452a-ab13-7ac5ac4825ee");
pub const IID_IUIAutomationInvokePattern = guid("fb377fbe-8ea6-46d5-9c73-6499642d3059");
pub const IID_IUIAutomationTogglePattern = guid("94cf8058-9b8d-4ab9-8bfd-4cd0a33c8c70");
pub const IID_IUIAutomationExpandCollapsePattern = guid("619be086-1f4e-4ee4-bafa-210128738730");
pub const IID_IUIAutomationSelectionItemPattern = guid("a8efa66a-0fda-421a-9194-38021f3578ea");
pub const IID_IUIAutomationValuePattern = guid("a94cd8b1-0844-4cd6-9d2d-640537ab39e9");
pub const IID_IUIAutomationRangeValuePattern = guid("59213f4f-7346-49e5-b120-80555987a148");
pub const IID_IUIAutomationGridPattern = guid("414c3cdc-856b-4f5b-8538-3131c6302550");
pub const IID_IUIAutomationGridItemPattern = guid("78f8ef57-66c3-4e09-bd7c-e79b2004894d");
pub const IID_IUIAutomationTablePattern = guid("620e691c-ea96-4710-a850-754b24ce2417");
pub const IID_IUIAutomationTableItemPattern = guid("0b964eb3-ef2e-4464-9c79-61d61737a27e");
pub const IID_ITextProvider = guid("3589c92c-63f3-4367-99bb-ada653b77cf2");
pub const IID_ITextRangeProvider = guid("5347ad7b-c355-46f8-aff5-909033582f63");
pub const IID_IUIAutomationTextPattern = guid("32eba289-3583-42c9-9c59-3b6d9a1e9b6a");
pub const IID_IUIAutomationTextRange = guid("a543cc6a-f4ae-494b-8239-c814481187a8");
pub const IID_IUIAutomationTextRangeArray = guid("ce4ae76a-e717-4c98-81ea-47371d028eb6");
pub const IID_IUIAutomationEventHandler = guid("146c3c17-f12e-4e22-8c27-f894b9b79c69");
pub const IID_IUIAutomationFocusChangedEventHandler = guid("c270f6b5-5c69-4290-9745-7a7f97169468");
pub const IID_IUIAutomationPropertyChangedEventHandler = guid("40cd37d4-c756-4b0c-8c6f-bddfeeb13b50");
pub const IID_IUIAutomationStructureChangedEventHandler = guid("e81d1b4e-11c5-42f8-9754-e7036c79f054");

// ── VARIANT, BSTR, SAFEARRAY ────────────────────────────────────────────────────────────────────────

pub const VT_EMPTY: u16 = 0;
pub const VT_I4: u16 = 3;
pub const VT_BSTR: u16 = 8;
pub const VT_BOOL: u16 = 11;
pub const VT_UNKNOWN: u16 = 13;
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
        r8: f64,
        raw: [2]usize,
    } = .{ .raw = .{ 0, 0 } },

    pub fn int(v: i32) VARIANT {
        return .{ .vt = VT_I4, .data = .{ .l = v } };
    }
    pub fn boolean(v: bool) VARIANT {
        return .{ .vt = VT_BOOL, .data = .{ .b = if (v) VARIANT_TRUE else VARIANT_FALSE } };
    }
    pub fn float(v: f64) VARIANT {
        return .{ .vt = VT_R8, .data = .{ .r8 = v } };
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
extern "oleaut32" fn SafeArrayPutElement(*SAFEARRAY, *const i32, ?*anyopaque) callconv(.winapi) HRESULT;
extern "oleaut32" fn SafeArrayDestroy(*SAFEARRAY) callconv(.winapi) HRESULT;
extern "oleaut32" fn SafeArrayGetUBound(*SAFEARRAY, c_uint, *i32) callconv(.winapi) HRESULT;
extern "ole32" fn CoInitializeEx(?*anyopaque, u32) callconv(.winapi) HRESULT;
extern "ole32" fn CoUninitialize() callconv(.winapi) void;
extern "ole32" fn CoCreateInstance(*const GUID, ?*anyopaque, u32, *const GUID, *?*anyopaque) callconv(.winapi) HRESULT;

pub const COINIT_APARTMENTTHREADED: u32 = 0x2;
pub const CLSCTX_INPROC_SERVER: u32 = 0x1;

pub const RPC_E_CHANGED_MODE: HRESULT = @bitCast(@as(u32, 0x80010106));

/// How a thread that opens windows stands with COM, decided once per thread (see `threadApartment`).
pub const Apartment = enum {
    unknown,
    /// This library's `CoInitializeEx(STA)` succeeded (S_OK): its one reference is held for the life of the thread.
    ours_sta,
    /// The host had already made the thread an STA (S_FALSE); the host's reference keeps it, ours was dropped at once.
    foreign_sta,
    /// The host made the thread an MTA (RPC_E_CHANGED_MODE): there is no apartment of ours to call back into.
    mta,

    /// True where UI Automation may be told `ProviderOptions_UseComThreading`: it then calls the provider in the thread's STA.
    /// In an MTA that option would deliver calls on arbitrary RPC threads, racing the UI thread.
    pub fn comThreading(self: Apartment) bool {
        return self == .ours_sta or self == .foreign_sta;
    }
};

/// What `CoInitializeEx(STA)` answered, as an apartment kind. `unknown` for any other failure.
pub fn apartmentFromResult(hr: HRESULT) Apartment {
    if (hr == S_OK) return .ours_sta;
    if (hr == S_FALSE) return .foreign_sta;
    if (hr == RPC_E_CHANGED_MODE) return .mta;
    return .unknown;
}

threadlocal var thread_apartment: Apartment = .unknown;

/// The calling thread's apartment, made a COM STA on the FIRST call only (later calls make no COM call, so the count never
/// grows per window): S_OK keeps our single reference for the thread's life (UI Automation ties a provider to the apartment it
/// first saw, so leaving it between windows breaks the next), S_FALSE drops ours at once (the host's keeps the apartment), and
/// RPC_E_CHANGED_MODE records an MTA host thread, which is left alone.
/// `CoInitializeEx` for an STA, true when this call must be balanced by `uninitialize`. For a host that owns its thread's COM
/// lifetime (and tests); windows go through `threadApartment`.
pub fn initializeApartment() bool {
    const hr = CoInitializeEx(null, COINIT_APARTMENTTHREADED);
    return hr == S_OK or hr == S_FALSE;
}

pub fn threadApartment() Apartment {
    if (thread_apartment != .unknown) return thread_apartment;
    const hr = CoInitializeEx(null, COINIT_APARTMENTTHREADED);
    const a = apartmentFromResult(hr);
    if (a == .foreign_sta) CoUninitialize();
    thread_apartment = a;
    return a;
}

/// `CoInitializeEx` for the multithreaded apartment: a UI Automation client on a worker thread, as a screen reader's is. True when
/// this call must be balanced by `uninitialize`.
pub fn initializeMultithreaded() bool {
    const hr = CoInitializeEx(null, 0);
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

/// A one-dimensional SAFEARRAY of `VT_UNKNOWN` holding `items` (each AddRef'd by the array), the shape a pattern's header and
/// selection lists take; null on failure. The caller keeps its own references.
pub fn safeArrayOfUnknown(items: []const *anyopaque) ?*SAFEARRAY {
    const sa = SafeArrayCreateVector(VT_UNKNOWN, 0, @intCast(items.len)) orelse return null;
    for (items, 0..) |it, i| {
        const idx: i32 = @intCast(i);
        if (SafeArrayPutElement(sa, &idx, it) != S_OK) {
            _ = SafeArrayDestroy(sa);
            return null;
        }
    }
    return sa;
}

/// A one-dimensional SAFEARRAY of `VT_R8` holding `vals` (a text range's bounding rectangles: left, top, width, height per rectangle),
/// or null on failure.
pub fn safeArrayOfDouble(vals: []const f64) ?*SAFEARRAY {
    const sa = SafeArrayCreateVector(VT_R8, 0, @intCast(vals.len)) orelse return null;
    if (vals.len == 0) return sa;
    var data: ?*anyopaque = null;
    if (SafeArrayAccessData(sa, &data) != S_OK or data == null) {
        _ = SafeArrayDestroy(sa);
        return null;
    }
    const dst: [*]f64 = @ptrCast(@alignCast(data.?));
    @memcpy(dst[0..vals.len], vals);
    _ = SafeArrayUnaccessData(sa);
    return sa;
}

/// The doubles of a `VT_R8` SAFEARRAY into `out` (cut to its length), and the array freed: a client test reading what a provider returned.
pub fn takeDoubles(sa: *SAFEARRAY, out: []f64) []const f64 {
    defer _ = SafeArrayDestroy(sa);
    var ub: i32 = -1;
    if (SafeArrayGetUBound(sa, 1, &ub) != S_OK) return out[0..0];
    const n: usize = @intCast(ub + 1);
    var data: ?*anyopaque = null;
    if (SafeArrayAccessData(sa, &data) != S_OK or data == null) return out[0..0];
    defer _ = SafeArrayUnaccessData(sa);
    const src: [*]const f64 = @ptrCast(@alignCast(data.?));
    const k = @min(n, out.len);
    @memcpy(out[0..k], src[0..k]);
    return out[0..k];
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

// ── the pattern provider interfaces: IUnknown's three, then the methods in header order ──────────────────

pub const ExpandCollapseState = struct {
    pub const collapsed: i32 = 0;
    pub const expanded: i32 = 1;
    pub const leaf: i32 = 3;
};
pub const ToggleState = struct {
    pub const off: i32 = 0;
    pub const on: i32 = 1;
};

pub const IInvokeProvider = extern struct {
    vtbl: *const Vtbl,
    pub const Vtbl = extern struct { base: IUnknownVtbl, Invoke: *const fn (*anyopaque) callconv(.winapi) HRESULT };
};
pub const IToggleProvider = extern struct {
    vtbl: *const Vtbl,
    pub const Vtbl = extern struct {
        base: IUnknownVtbl,
        Toggle: *const fn (*anyopaque) callconv(.winapi) HRESULT,
        get_ToggleState: *const fn (*anyopaque, *i32) callconv(.winapi) HRESULT,
    };
};
pub const IExpandCollapseProvider = extern struct {
    vtbl: *const Vtbl,
    pub const Vtbl = extern struct {
        base: IUnknownVtbl,
        Expand: *const fn (*anyopaque) callconv(.winapi) HRESULT,
        Collapse: *const fn (*anyopaque) callconv(.winapi) HRESULT,
        get_ExpandCollapseState: *const fn (*anyopaque, *i32) callconv(.winapi) HRESULT,
    };
};
pub const ISelectionItemProvider = extern struct {
    vtbl: *const Vtbl,
    pub const Vtbl = extern struct {
        base: IUnknownVtbl,
        Select: *const fn (*anyopaque) callconv(.winapi) HRESULT,
        AddToSelection: *const fn (*anyopaque) callconv(.winapi) HRESULT,
        RemoveFromSelection: *const fn (*anyopaque) callconv(.winapi) HRESULT,
        get_IsSelected: *const fn (*anyopaque, *i32) callconv(.winapi) HRESULT,
        get_SelectionContainer: *const fn (*anyopaque, *?*IRawElementProviderSimple) callconv(.winapi) HRESULT,
    };
};
pub const ISelectionProvider = extern struct {
    vtbl: *const Vtbl,
    pub const Vtbl = extern struct {
        base: IUnknownVtbl,
        GetSelection: *const fn (*anyopaque, *?*SAFEARRAY) callconv(.winapi) HRESULT,
        get_CanSelectMultiple: *const fn (*anyopaque, *i32) callconv(.winapi) HRESULT,
        get_IsSelectionRequired: *const fn (*anyopaque, *i32) callconv(.winapi) HRESULT,
    };
};
pub const IValueProvider = extern struct {
    vtbl: *const Vtbl,
    pub const Vtbl = extern struct {
        base: IUnknownVtbl,
        SetValue: *const fn (*anyopaque, ?[*:0]const u16) callconv(.winapi) HRESULT,
        get_Value: *const fn (*anyopaque, *?[*:0]u16) callconv(.winapi) HRESULT,
        get_IsReadOnly: *const fn (*anyopaque, *i32) callconv(.winapi) HRESULT,
    };
};
pub const IRangeValueProvider = extern struct {
    vtbl: *const Vtbl,
    pub const Vtbl = extern struct {
        base: IUnknownVtbl,
        SetValue: *const fn (*anyopaque, f64) callconv(.winapi) HRESULT,
        get_Value: *const fn (*anyopaque, *f64) callconv(.winapi) HRESULT,
        get_IsReadOnly: *const fn (*anyopaque, *i32) callconv(.winapi) HRESULT,
        get_Maximum: *const fn (*anyopaque, *f64) callconv(.winapi) HRESULT,
        get_Minimum: *const fn (*anyopaque, *f64) callconv(.winapi) HRESULT,
        get_LargeChange: *const fn (*anyopaque, *f64) callconv(.winapi) HRESULT,
        get_SmallChange: *const fn (*anyopaque, *f64) callconv(.winapi) HRESULT,
    };
};
pub const IGridProvider = extern struct {
    vtbl: *const Vtbl,
    pub const Vtbl = extern struct {
        base: IUnknownVtbl,
        GetItem: *const fn (*anyopaque, i32, i32, *?*IRawElementProviderSimple) callconv(.winapi) HRESULT,
        get_RowCount: *const fn (*anyopaque, *i32) callconv(.winapi) HRESULT,
        get_ColumnCount: *const fn (*anyopaque, *i32) callconv(.winapi) HRESULT,
    };
};
pub const ITableProvider = extern struct {
    vtbl: *const Vtbl,
    pub const Vtbl = extern struct {
        base: IUnknownVtbl,
        GetRowHeaders: *const fn (*anyopaque, *?*SAFEARRAY) callconv(.winapi) HRESULT,
        GetColumnHeaders: *const fn (*anyopaque, *?*SAFEARRAY) callconv(.winapi) HRESULT,
        get_RowOrColumnMajor: *const fn (*anyopaque, *i32) callconv(.winapi) HRESULT,
    };
};
pub const IGridItemProvider = extern struct {
    vtbl: *const Vtbl,
    pub const Vtbl = extern struct {
        base: IUnknownVtbl,
        get_Row: *const fn (*anyopaque, *i32) callconv(.winapi) HRESULT,
        get_Column: *const fn (*anyopaque, *i32) callconv(.winapi) HRESULT,
        get_RowSpan: *const fn (*anyopaque, *i32) callconv(.winapi) HRESULT,
        get_ColumnSpan: *const fn (*anyopaque, *i32) callconv(.winapi) HRESULT,
        get_ContainingGrid: *const fn (*anyopaque, *?*IRawElementProviderSimple) callconv(.winapi) HRESULT,
    };
};
pub const ITableItemProvider = extern struct {
    vtbl: *const Vtbl,
    pub const Vtbl = extern struct {
        base: IUnknownVtbl,
        GetRowHeaderItems: *const fn (*anyopaque, *?*SAFEARRAY) callconv(.winapi) HRESULT,
        GetColumnHeaderItems: *const fn (*anyopaque, *?*SAFEARRAY) callconv(.winapi) HRESULT,
    };
};

// ── uiautomationcore.dll (uiautomationcoreapi.h) ─────────────────────────────────────────────────────

/// `UiaPoint`: a screen point as the Text pattern takes it (by value, a pair of doubles).
pub const UiaPoint = extern struct { x: f64, y: f64 };

/// `TextUnit`, `TextPatternRangeEndpoint` and `SupportedTextSelection` (UIAutomationCore.h).
pub const SupportedTextSelection = struct {
    pub const none: i32 = 0;
    pub const single: i32 = 1;
};

pub const ITextProvider = extern struct {
    vtbl: *const Vtbl,
    pub const Vtbl = extern struct {
        base: IUnknownVtbl,
        GetSelection: *const fn (*anyopaque, *?*SAFEARRAY) callconv(.winapi) HRESULT,
        GetVisibleRanges: *const fn (*anyopaque, *?*SAFEARRAY) callconv(.winapi) HRESULT,
        RangeFromChild: *const fn (*anyopaque, ?*IRawElementProviderSimple, *?*ITextRangeProvider) callconv(.winapi) HRESULT,
        RangeFromPoint: *const fn (*anyopaque, UiaPoint, *?*ITextRangeProvider) callconv(.winapi) HRESULT,
        get_DocumentRange: *const fn (*anyopaque, *?*ITextRangeProvider) callconv(.winapi) HRESULT,
        get_SupportedTextSelection: *const fn (*anyopaque, *i32) callconv(.winapi) HRESULT,
    };
};

pub const ITextRangeProvider = extern struct {
    vtbl: *const Vtbl,
    pub const Vtbl = extern struct {
        base: IUnknownVtbl,
        Clone: *const fn (*anyopaque, *?*ITextRangeProvider) callconv(.winapi) HRESULT,
        Compare: *const fn (*anyopaque, ?*ITextRangeProvider, *i32) callconv(.winapi) HRESULT,
        CompareEndpoints: *const fn (*anyopaque, i32, ?*ITextRangeProvider, i32, *i32) callconv(.winapi) HRESULT,
        ExpandToEnclosingUnit: *const fn (*anyopaque, i32) callconv(.winapi) HRESULT,
        FindAttribute: *const fn (*anyopaque, i32, VARIANT, i32, *?*ITextRangeProvider) callconv(.winapi) HRESULT,
        FindText: *const fn (*anyopaque, ?[*:0]const u16, i32, i32, *?*ITextRangeProvider) callconv(.winapi) HRESULT,
        GetAttributeValue: *const fn (*anyopaque, i32, *VARIANT) callconv(.winapi) HRESULT,
        GetBoundingRectangles: *const fn (*anyopaque, *?*SAFEARRAY) callconv(.winapi) HRESULT,
        GetEnclosingElement: *const fn (*anyopaque, *?*IRawElementProviderSimple) callconv(.winapi) HRESULT,
        GetText: *const fn (*anyopaque, i32, *?[*:0]u16) callconv(.winapi) HRESULT,
        Move: *const fn (*anyopaque, i32, i32, *i32) callconv(.winapi) HRESULT,
        MoveEndpointByUnit: *const fn (*anyopaque, i32, i32, i32, *i32) callconv(.winapi) HRESULT,
        MoveEndpointByRange: *const fn (*anyopaque, i32, ?*ITextRangeProvider, i32) callconv(.winapi) HRESULT,
        Select: *const fn (*anyopaque) callconv(.winapi) HRESULT,
        AddToSelection: *const fn (*anyopaque) callconv(.winapi) HRESULT,
        RemoveFromSelection: *const fn (*anyopaque) callconv(.winapi) HRESULT,
        ScrollIntoView: *const fn (*anyopaque, i32) callconv(.winapi) HRESULT,
        GetChildren: *const fn (*anyopaque, *?*SAFEARRAY) callconv(.winapi) HRESULT,
    };
};

pub const UiaRootObjectId: i32 = -25;
pub const UiaAppendRuntimeId: i32 = 3;

pub extern "uiautomationcore" fn UiaReturnRawElementProvider(?*anyopaque, usize, isize, ?*IRawElementProviderSimple) callconv(.winapi) isize;
pub extern "uiautomationcore" fn UiaHostProviderFromHwnd(?*anyopaque, *?*IRawElementProviderSimple) callconv(.winapi) HRESULT;
pub extern "uiautomationcore" fn UiaDisconnectProvider(?*IRawElementProviderSimple) callconv(.winapi) HRESULT;
pub extern "uiautomationcore" fn UiaGetReservedNotSupportedValue(*?*anyopaque) callconv(.winapi) HRESULT;
pub extern "uiautomationcore" fn UiaClientsAreListening() callconv(.winapi) i32;
pub extern "uiautomationcore" fn UiaRaiseAutomationEvent(?*IRawElementProviderSimple, i32) callconv(.winapi) HRESULT;
pub extern "uiautomationcore" fn UiaRaiseAutomationPropertyChangedEvent(?*IRawElementProviderSimple, i32, VARIANT, VARIANT) callconv(.winapi) HRESULT;
pub extern "uiautomationcore" fn UiaRaiseStructureChangedEvent(?*IRawElementProviderSimple, i32, ?[*]const i32, i32) callconv(.winapi) HRESULT;

/// `StructureChangeType` (UIAutomationCore.h).
pub const StructureChange = struct {
    pub const child_added: i32 = 0;
    pub const child_removed: i32 = 1;
    pub const children_invalidated: i32 = 2;
    pub const children_bulk_added: i32 = 3;
    pub const children_bulk_removed: i32 = 4;
    pub const children_reordered: i32 = 5;
};

// ── the client side (UIAutomationClient.h), only as far as the real-Windows tests walk the tree ──────────
// Slots the tests do not call are `Slot` pads, so a field's position is its header position (checked below).

const Slot = ?*const anyopaque;

pub const IUIAutomationElement = extern struct {
    vtbl: *const Vtbl,
    pub const Vtbl = extern struct {
        base: IUnknownVtbl,
        SetFocus: *const fn (*anyopaque) callconv(.winapi) HRESULT,
        _p1a: [6]Slot, // GetRuntimeId .. BuildUpdatedCache
        GetCurrentPropertyValue: *const fn (*anyopaque, i32, *VARIANT) callconv(.winapi) HRESULT,
        _p1b: [5]Slot, // GetCurrentPropertyValueEx .. GetCachedPatternAs
        GetCurrentPattern: *const fn (*anyopaque, i32, *?*anyopaque) callconv(.winapi) HRESULT,
        _p1c: [4]Slot, // GetCachedPattern .. get_CurrentProcessId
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

/// The client-side pattern interfaces (UIAutomationClient.h), as far as the real-Windows tests drive them: `Current*` getters only.
/// Any COM object by its `IUnknown`, for a test to `QueryInterface` and `release` through.
pub const IUnknownObj = extern struct {
    vtbl: *const Vtbl,
    pub const Vtbl = extern struct { base: IUnknownVtbl };
};
pub const IUIAutomationInvokePattern = extern struct {
    vtbl: *const Vtbl,
    pub const Vtbl = extern struct { base: IUnknownVtbl, Invoke: *const fn (*anyopaque) callconv(.winapi) HRESULT };
};
pub const IUIAutomationTogglePattern = extern struct {
    vtbl: *const Vtbl,
    pub const Vtbl = extern struct {
        base: IUnknownVtbl,
        Toggle: *const fn (*anyopaque) callconv(.winapi) HRESULT,
        get_CurrentToggleState: *const fn (*anyopaque, *i32) callconv(.winapi) HRESULT,
    };
};
pub const IUIAutomationExpandCollapsePattern = extern struct {
    vtbl: *const Vtbl,
    pub const Vtbl = extern struct {
        base: IUnknownVtbl,
        Expand: *const fn (*anyopaque) callconv(.winapi) HRESULT,
        Collapse: *const fn (*anyopaque) callconv(.winapi) HRESULT,
        get_CurrentExpandCollapseState: *const fn (*anyopaque, *i32) callconv(.winapi) HRESULT,
    };
};
pub const IUIAutomationSelectionItemPattern = extern struct {
    vtbl: *const Vtbl,
    pub const Vtbl = extern struct {
        base: IUnknownVtbl,
        Select: *const fn (*anyopaque) callconv(.winapi) HRESULT,
        AddToSelection: *const fn (*anyopaque) callconv(.winapi) HRESULT,
        RemoveFromSelection: *const fn (*anyopaque) callconv(.winapi) HRESULT,
        get_CurrentIsSelected: *const fn (*anyopaque, *i32) callconv(.winapi) HRESULT,
        get_CurrentSelectionContainer: *const fn (*anyopaque, *?*IUIAutomationElement) callconv(.winapi) HRESULT,
    };
};
pub const IUIAutomationValuePattern = extern struct {
    vtbl: *const Vtbl,
    pub const Vtbl = extern struct {
        base: IUnknownVtbl,
        SetValue: *const fn (*anyopaque, ?[*:0]const u16) callconv(.winapi) HRESULT,
        get_CurrentValue: *const fn (*anyopaque, *?[*:0]u16) callconv(.winapi) HRESULT,
        get_CurrentIsReadOnly: *const fn (*anyopaque, *i32) callconv(.winapi) HRESULT,
    };
};
pub const IUIAutomationRangeValuePattern = extern struct {
    vtbl: *const Vtbl,
    pub const Vtbl = extern struct {
        base: IUnknownVtbl,
        SetValue: *const fn (*anyopaque, f64) callconv(.winapi) HRESULT,
        get_CurrentValue: *const fn (*anyopaque, *f64) callconv(.winapi) HRESULT,
        get_CurrentIsReadOnly: *const fn (*anyopaque, *i32) callconv(.winapi) HRESULT,
        get_CurrentMaximum: *const fn (*anyopaque, *f64) callconv(.winapi) HRESULT,
        get_CurrentMinimum: *const fn (*anyopaque, *f64) callconv(.winapi) HRESULT,
    };
};
pub const IUIAutomationElementArray = extern struct {
    vtbl: *const Vtbl,
    pub const Vtbl = extern struct {
        base: IUnknownVtbl,
        get_Length: *const fn (*anyopaque, *i32) callconv(.winapi) HRESULT,
        GetElement: *const fn (*anyopaque, i32, *?*IUIAutomationElement) callconv(.winapi) HRESULT,
    };
};
pub const IUIAutomationGridPattern = extern struct {
    vtbl: *const Vtbl,
    pub const Vtbl = extern struct {
        base: IUnknownVtbl,
        GetItem: *const fn (*anyopaque, i32, i32, *?*IUIAutomationElement) callconv(.winapi) HRESULT,
        get_CurrentRowCount: *const fn (*anyopaque, *i32) callconv(.winapi) HRESULT,
        get_CurrentColumnCount: *const fn (*anyopaque, *i32) callconv(.winapi) HRESULT,
    };
};
pub const IUIAutomationGridItemPattern = extern struct {
    vtbl: *const Vtbl,
    pub const Vtbl = extern struct {
        base: IUnknownVtbl,
        get_CurrentContainingGrid: *const fn (*anyopaque, *?*IUIAutomationElement) callconv(.winapi) HRESULT,
        get_CurrentRow: *const fn (*anyopaque, *i32) callconv(.winapi) HRESULT,
        get_CurrentColumn: *const fn (*anyopaque, *i32) callconv(.winapi) HRESULT,
    };
};
pub const IUIAutomationTablePattern = extern struct {
    vtbl: *const Vtbl,
    pub const Vtbl = extern struct {
        base: IUnknownVtbl,
        GetCurrentRowHeaders: *const fn (*anyopaque, *?*IUIAutomationElementArray) callconv(.winapi) HRESULT,
        GetCurrentColumnHeaders: *const fn (*anyopaque, *?*IUIAutomationElementArray) callconv(.winapi) HRESULT,
        get_CurrentRowOrColumnMajor: *const fn (*anyopaque, *i32) callconv(.winapi) HRESULT,
    };
};
pub const IUIAutomationTableItemPattern = extern struct {
    vtbl: *const Vtbl,
    pub const Vtbl = extern struct {
        base: IUnknownVtbl,
        GetCurrentRowHeaderItems: *const fn (*anyopaque, *?*IUIAutomationElementArray) callconv(.winapi) HRESULT,
        GetCurrentColumnHeaderItems: *const fn (*anyopaque, *?*IUIAutomationElementArray) callconv(.winapi) HRESULT,
    };
};

pub const IUIAutomationTextRange = extern struct {
    vtbl: *const Vtbl,
    pub const Vtbl = extern struct {
        base: IUnknownVtbl,
        Clone: *const fn (*anyopaque, *?*IUIAutomationTextRange) callconv(.winapi) HRESULT,
        Compare: *const fn (*anyopaque, *IUIAutomationTextRange, *i32) callconv(.winapi) HRESULT,
        CompareEndpoints: *const fn (*anyopaque, i32, *IUIAutomationTextRange, i32, *i32) callconv(.winapi) HRESULT,
        ExpandToEnclosingUnit: *const fn (*anyopaque, i32) callconv(.winapi) HRESULT,
        _p1: [2]Slot, // FindAttribute, FindText
        GetAttributeValue: *const fn (*anyopaque, i32, *VARIANT) callconv(.winapi) HRESULT,
        GetBoundingRectangles: *const fn (*anyopaque, *?*SAFEARRAY) callconv(.winapi) HRESULT,
        GetEnclosingElement: *const fn (*anyopaque, *?*IUIAutomationElement) callconv(.winapi) HRESULT,
        GetText: *const fn (*anyopaque, i32, *?[*:0]u16) callconv(.winapi) HRESULT,
        Move: *const fn (*anyopaque, i32, i32, *i32) callconv(.winapi) HRESULT,
        MoveEndpointByUnit: *const fn (*anyopaque, i32, i32, i32, *i32) callconv(.winapi) HRESULT,
        MoveEndpointByRange: *const fn (*anyopaque, i32, *IUIAutomationTextRange, i32) callconv(.winapi) HRESULT,
        Select: *const fn (*anyopaque) callconv(.winapi) HRESULT,
        AddToSelection: *const fn (*anyopaque) callconv(.winapi) HRESULT,
        RemoveFromSelection: *const fn (*anyopaque) callconv(.winapi) HRESULT,
        ScrollIntoView: *const fn (*anyopaque, i32) callconv(.winapi) HRESULT,
        _p2: [1]Slot, // GetChildren
    };
};
pub const IUIAutomationTextRangeArray = extern struct {
    vtbl: *const Vtbl,
    pub const Vtbl = extern struct {
        base: IUnknownVtbl,
        get_Length: *const fn (*anyopaque, *i32) callconv(.winapi) HRESULT,
        GetElement: *const fn (*anyopaque, i32, *?*IUIAutomationTextRange) callconv(.winapi) HRESULT,
    };
};
pub const IUIAutomationTextPattern = extern struct {
    vtbl: *const Vtbl,
    pub const Vtbl = extern struct {
        base: IUnknownVtbl,
        RangeFromPoint: *const fn (*anyopaque, Point, *?*IUIAutomationTextRange) callconv(.winapi) HRESULT,
        RangeFromChild: *const fn (*anyopaque, *IUIAutomationElement, *?*IUIAutomationTextRange) callconv(.winapi) HRESULT,
        GetSelection: *const fn (*anyopaque, *?*IUIAutomationTextRangeArray) callconv(.winapi) HRESULT,
        GetVisibleRanges: *const fn (*anyopaque, *?*IUIAutomationTextRangeArray) callconv(.winapi) HRESULT,
        get_DocumentRange: *const fn (*anyopaque, *?*IUIAutomationTextRange) callconv(.winapi) HRESULT,
        get_SupportedTextSelection: *const fn (*anyopaque, *i32) callconv(.winapi) HRESULT,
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
        _p3: [17]Slot, // ContentViewWalker .. CreateNotCondition
        AddAutomationEventHandler: *const fn (*anyopaque, i32, *IUIAutomationElement, i32, ?*anyopaque, *anyopaque) callconv(.winapi) HRESULT,
        _p4: [1]Slot, // RemoveAutomationEventHandler
        _p5: [1]Slot, // AddPropertyChangedEventHandlerNativeArray
        AddPropertyChangedEventHandler: *const fn (*anyopaque, *IUIAutomationElement, i32, ?*anyopaque, *anyopaque, *SAFEARRAY) callconv(.winapi) HRESULT,
        _p6: [1]Slot, // RemovePropertyChangedEventHandler
        AddStructureChangedEventHandler: *const fn (*anyopaque, *IUIAutomationElement, i32, ?*anyopaque, *anyopaque) callconv(.winapi) HRESULT,
        _p7: [1]Slot, // RemoveStructureChangedEventHandler
        AddFocusChangedEventHandler: *const fn (*anyopaque, ?*anyopaque, *anyopaque) callconv(.winapi) HRESULT,
        _p8: [1]Slot, // RemoveFocusChangedEventHandler
        RemoveAllEventHandlers: *const fn (*anyopaque) callconv(.winapi) HRESULT,
    };
};

/// `TreeScope_Subtree`.
pub const TreeScope_Subtree: i32 = 7;

/// The client's event-handler interfaces (UIAutomationClient.h), implemented by a test's own handler object: the slot after
/// `IUnknown`'s three is the one handle method.
pub const IUIAutomationFocusChangedEventHandler = extern struct {
    vtbl: *const Vtbl,
    pub const Vtbl = extern struct { base: IUnknownVtbl, HandleFocusChangedEvent: *const fn (*anyopaque, ?*IUIAutomationElement) callconv(.winapi) HRESULT };
};
pub const IUIAutomationPropertyChangedEventHandler = extern struct {
    vtbl: *const Vtbl,
    pub const Vtbl = extern struct { base: IUnknownVtbl, HandlePropertyChangedEvent: *const fn (*anyopaque, ?*IUIAutomationElement, i32, VARIANT) callconv(.winapi) HRESULT };
};
pub const IUIAutomationStructureChangedEventHandler = extern struct {
    vtbl: *const Vtbl,
    pub const Vtbl = extern struct { base: IUnknownVtbl, HandleStructureChangedEvent: *const fn (*anyopaque, ?*IUIAutomationElement, i32, ?*SAFEARRAY) callconv(.winapi) HRESULT };
};
pub const IUIAutomationEventHandler = extern struct {
    vtbl: *const Vtbl,
    pub const Vtbl = extern struct { base: IUnknownVtbl, HandleAutomationEvent: *const fn (*anyopaque, ?*IUIAutomationElement, i32) callconv(.winapi) HRESULT };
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
    // The event registrations: AddAutomationEventHandler 33, AddPropertyChangedEventHandler 36, AddStructureChangedEventHandler 38,
    // AddFocusChangedEventHandler 40, RemoveAllEventHandlers 42.
    std.debug.assert(slot(V, "AddAutomationEventHandler") == 33 and slot(V, "AddPropertyChangedEventHandler") == 36 and slot(V, "AddStructureChangedEventHandler") == 38);
    std.debug.assert(slot(V, "AddFocusChangedEventHandler") == 40 and slot(V, "RemoveAllEventHandlers") == 42);
    // IUIAutomationElement: ControlType 22, Name 24, AccessKey 26, HasKeyboardFocus 27, IsEnabled 29, AutomationId 30,
    // IsPassword 36, IsOffscreen 39, BoundingRectangle 44.
    std.debug.assert(slot(E, "SetFocus") == 4 and slot(E, "GetCurrentPattern") == 17);
    std.debug.assert(slot(E, "GetCurrentPropertyValue") == 11 and slot(E, "get_CurrentControlType") == 22 and slot(E, "get_CurrentName") == 24 and slot(E, "get_CurrentAccessKey") == 26);
    std.debug.assert(slot(E, "get_CurrentHasKeyboardFocus") == 27 and slot(E, "get_CurrentIsEnabled") == 29 and slot(E, "get_CurrentAutomationId") == 30);
    std.debug.assert(slot(E, "get_CurrentIsPassword") == 36 and slot(E, "get_CurrentIsOffscreen") == 39 and slot(E, "get_CurrentBoundingRectangle") == 44);
    // IUIAutomationTreeWalker: Parent 4, FirstChild 5, LastChild 6, NextSibling 7, PreviousSibling 8.
    std.debug.assert(slot(T, "GetParentElement") == 4 and slot(T, "GetFirstChildElement") == 5 and slot(T, "GetPreviousSiblingElement") == 8);
    // Client patterns (headers' orders): Invoke 4; Toggle 4,5; ExpandCollapse 4..6; SelectionItem 4..8; Value 4..6; RangeValue 4..8;
    // Grid GetItem 4, RowCount 5, ColumnCount 6; GridItem ContainingGrid 4, Row 5, Column 6; Table 4..6; TableItem 4, 5; array 4, 5.
    std.debug.assert(slot(IUIAutomationSelectionItemPattern.Vtbl, "get_CurrentSelectionContainer") == 8);
    std.debug.assert(slot(IUIAutomationRangeValuePattern.Vtbl, "get_CurrentMinimum") == 8 and slot(IUIAutomationValuePattern.Vtbl, "get_CurrentIsReadOnly") == 6);
    std.debug.assert(slot(IUIAutomationGridPattern.Vtbl, "get_CurrentColumnCount") == 6 and slot(IUIAutomationGridItemPattern.Vtbl, "get_CurrentColumn") == 6);
    std.debug.assert(slot(IUIAutomationTablePattern.Vtbl, "get_CurrentRowOrColumnMajor") == 6 and slot(IUIAutomationElementArray.Vtbl, "GetElement") == 5);
    // Provider patterns (headers' orders).
    std.debug.assert(slot(ISelectionItemProvider.Vtbl, "get_SelectionContainer") == 8 and slot(IRangeValueProvider.Vtbl, "get_SmallChange") == 10);
    std.debug.assert(slot(IGridProvider.Vtbl, "get_ColumnCount") == 6 and slot(IGridItemProvider.Vtbl, "get_ContainingGrid") == 8);
    std.debug.assert(slot(ITableProvider.Vtbl, "get_RowOrColumnMajor") == 6 and slot(ITableItemProvider.Vtbl, "GetColumnHeaderItems") == 5);
    std.debug.assert(slot(IValueProvider.Vtbl, "get_IsReadOnly") == 6 and slot(IExpandCollapseProvider.Vtbl, "get_ExpandCollapseState") == 6);
    // Text pattern (uiautomationcore.h / uiautomationclient.h, header order): ITextProvider GetSelection 4 .. get_SupportedTextSelection 9;
    // ITextRangeProvider Clone 4, Compare 5, CompareEndpoints 6, ExpandToEnclosingUnit 7, FindAttribute 8, FindText 9, GetAttributeValue 10,
    // GetBoundingRectangles 11, GetEnclosingElement 12, GetText 13, Move 14, MoveEndpointByUnit 15, MoveEndpointByRange 16, Select 17,
    // AddToSelection 18, RemoveFromSelection 19, ScrollIntoView 20, GetChildren 21; the client's range is the same, its pattern RangeFromPoint 4 ..
    // get_SupportedTextSelection 9, its array get_Length 4, GetElement 5.
    std.debug.assert(slot(ITextProvider.Vtbl, "GetSelection") == 4 and slot(ITextProvider.Vtbl, "RangeFromPoint") == 7 and slot(ITextProvider.Vtbl, "get_SupportedTextSelection") == 9);
    std.debug.assert(slot(ITextRangeProvider.Vtbl, "Clone") == 4 and slot(ITextRangeProvider.Vtbl, "CompareEndpoints") == 6 and slot(ITextRangeProvider.Vtbl, "FindText") == 9);
    std.debug.assert(slot(ITextRangeProvider.Vtbl, "GetBoundingRectangles") == 11 and slot(ITextRangeProvider.Vtbl, "GetText") == 13 and slot(ITextRangeProvider.Vtbl, "Move") == 14);
    std.debug.assert(slot(ITextRangeProvider.Vtbl, "MoveEndpointByRange") == 16 and slot(ITextRangeProvider.Vtbl, "Select") == 17 and slot(ITextRangeProvider.Vtbl, "GetChildren") == 21);
    std.debug.assert(slot(IUIAutomationTextRange.Vtbl, "Clone") == 4 and slot(IUIAutomationTextRange.Vtbl, "GetAttributeValue") == 10 and slot(IUIAutomationTextRange.Vtbl, "GetText") == 13);
    std.debug.assert(slot(IUIAutomationTextRange.Vtbl, "MoveEndpointByUnit") == 15 and slot(IUIAutomationTextRange.Vtbl, "ScrollIntoView") == 20 and slot(IUIAutomationTextRange.Vtbl, "_p2") == 21);
    std.debug.assert(slot(IUIAutomationTextPattern.Vtbl, "RangeFromPoint") == 4 and slot(IUIAutomationTextPattern.Vtbl, "get_SupportedTextSelection") == 9);
    std.debug.assert(slot(IUIAutomationTextRangeArray.Vtbl, "GetElement") == 5);
    std.debug.assert(@sizeOf(UiaPoint) == 16);
    // Provider vtables: IUnknown's three, then the interface's own in header order.
    std.debug.assert(slot(IRawElementProviderSimple.Vtbl, "get_HostRawElementProvider") == 7);
    std.debug.assert(slot(IRawElementProviderFragment.Vtbl, "get_FragmentRoot") == 9 and slot(IRawElementProviderFragment.Vtbl, "Navigate") == 4);
    std.debug.assert(slot(IRawElementProviderFragmentRoot.Vtbl, "GetFocus") == 5);
}

const testing = std.testing;

test "com: the apartment decision: S_OK is ours, S_FALSE is the host's, RPC_E_CHANGED_MODE is an MTA that gets no UseComThreading" {
    try std.testing.expectEqual(Apartment.ours_sta, apartmentFromResult(S_OK));
    try std.testing.expectEqual(Apartment.foreign_sta, apartmentFromResult(S_FALSE));
    try std.testing.expectEqual(Apartment.mta, apartmentFromResult(RPC_E_CHANGED_MODE));
    try std.testing.expectEqual(Apartment.unknown, apartmentFromResult(E_FAIL));
    try std.testing.expect(Apartment.ours_sta.comThreading());
    try std.testing.expect(Apartment.foreign_sta.comThreading());
    try std.testing.expect(!Apartment.mta.comThreading());
    try std.testing.expect(!Apartment.unknown.comThreading());
}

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
