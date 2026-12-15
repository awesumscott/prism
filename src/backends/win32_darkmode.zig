//! Windows dark mode for the Win32 target: the one module that names an uxtheme ordinal or a dark theme class.
//!
//! Most of what makes a native window dark has no documented API: `uxtheme.dll` exports `ShouldAppsUseDarkMode` (132),
//! `AllowDarkModeForWindow` (133), `SetPreferredAppMode` (135), `FlushMenuThemes` (136) and `RefreshImmersiveColorPolicyState`
//! (104) by ordinal only, and `DarkMode_Explorer` / `DarkMode_CFD` are visual-style class names the shell uses. The owner's call
//! (2026-12-14): use them, contained here, so a Windows update that breaks one is a one-file change.
//!
//! The gate. Every call is a no-op unless `available()`: the build is at least `min_build` (18362, Windows 10 1903: the first build
//! where ordinal 135 is `SetPreferredAppMode(PreferredAppMode)`; on 17763 the same ordinal is `AllowDarkModeForApp(BOOL)`, a different
//! function, so 1809 is excluded, not special-cased; there is no upper bound), all five ordinals resolved (a partial set is treated
//! as none), and `PRISM_WIN32_NO_DARKMODE` is not `1`. A missing ordinal therefore degrades to light; it never crashes.
//!
//! The OS-scheme question has a caveat the caller owns: `ShouldAppsUseDarkMode` answers the process's CURRENT app mode, so after
//! `setPreferredAppMode(.force_dark)` it reports dark whatever the user's setting is. A host that follows the system keeps the mode
//! at `.allow_dark` (the user's own setting then comes through) and only forces it for a window whose theme says so.
//!
//! The logic (gate, dispatch) is platform-free and host-tested; the Windows calls sit behind `builtin.os.tag == .windows`.

const std = @import("std");
const builtin = @import("builtin");

const is_windows = builtin.os.tag == .windows;

/// An HWND, kept opaque so this file carries no dependency on the window module.
pub const HWND = ?*anyopaque;

/// `PreferredAppMode`: what `SetPreferredAppMode` (ordinal 135) takes.
pub const AppMode = enum(i32) { default = 0, allow_dark = 1, force_dark = 2, force_light = 3 };

/// The first build where ordinal 135 is `SetPreferredAppMode` (Windows 10 1903).
pub const min_build: u32 = 18362;

/// The uxtheme ordinals this module resolves.
pub const ord = struct {
    pub const refresh_policy: u16 = 104; // RefreshImmersiveColorPolicyState()
    pub const should_apps_use_dark: u16 = 132; // ShouldAppsUseDarkMode() -> BOOL
    pub const allow_dark_for_window: u16 = 133; // AllowDarkModeForWindow(HWND, BOOL) -> BOOL
    pub const set_preferred_app_mode: u16 = 135; // SetPreferredAppMode(PreferredAppMode) -> PreferredAppMode (the previous)
    pub const flush_menu_themes: u16 = 136; // FlushMenuThemes()
};

/// DWMWA_USE_IMMERSIVE_DARK_MODE: 20 from build 18985 (documented); 19 on the builds before it, from 18362.
const dwma_dark_new: u32 = 20;
const dwma_dark_old: u32 = 19;
const title_bar_new_from: u32 = 18985;

/// Which DWM attribute carries the title bar's dark flag on `build`, or null before 18362. The title bar is the one lever that is a
/// documented API, so it is gated by the build number alone, not by the undocumented ordinals; only the kill switch (which turns
/// every lever off) also applies.
pub fn titleBarAttr(build: u32) ?u32 {
    if (build >= title_bar_new_from) return dwma_dark_new;
    if (build >= min_build) return dwma_dark_old;
    return null;
}

/// The visual-style classes a dark control takes (`SetWindowTheme(hwnd, class, null)`).
pub const class_explorer: [:0]const u16 = std.unicode.utf8ToUtf16LeStringLiteral("DarkMode_Explorer");
pub const class_cfd: [:0]const u16 = std.unicode.utf8ToUtf16LeStringLiteral("DarkMode_CFD");

/// The resolved entry points: all of them or none.
pub const Api = struct {
    refresh_policy: *const fn () callconv(.winapi) void,
    should_apps_use_dark: *const fn () callconv(.winapi) i32,
    allow_dark_for_window: *const fn (HWND, i32) callconv(.winapi) i32,
    set_preferred_app_mode: *const fn (i32) callconv(.winapi) i32,
    flush_menu_themes: *const fn () callconv(.winapi) void,
};

/// Whether the gate passes: a build at least `min_build` and the kill switch off.
pub fn gateOpen(build: u32, killed: bool) bool {
    return !killed and build >= min_build;
}

/// The resolved set, or null: the gate closed, or any ordinal absent. `lookup(ordinal)` is `GetProcAddress` on uxtheme by ordinal
/// (a fake in the tests); it is not called at all when the gate is closed.
pub fn resolveApi(build: u32, killed: bool, lookup: anytype) ?Api {
    if (!gateOpen(build, killed)) return null;
    const refresh = lookup(ord.refresh_policy) orelse return null;
    const should = lookup(ord.should_apps_use_dark) orelse return null;
    const allow = lookup(ord.allow_dark_for_window) orelse return null;
    const set_mode = lookup(ord.set_preferred_app_mode) orelse return null;
    const flush = lookup(ord.flush_menu_themes) orelse return null;
    return .{
        .refresh_policy = @ptrCast(refresh),
        .should_apps_use_dark = @ptrCast(should),
        .allow_dark_for_window = @ptrCast(allow),
        .set_preferred_app_mode = @ptrCast(set_mode),
        .flush_menu_themes = @ptrCast(flush),
    };
}

/// The ordinal calls behind the gate: every method is a no-op (a false / null answer) when `api` is null. The module's free functions
/// run one of these over the process's resolved set; the tests run one over a fake set.
pub const Table = struct {
    api: ?Api,

    pub fn available(self: Table) bool {
        return self.api != null;
    }

    /// The OS's dark app preference through ordinal 132, false when unavailable. Under high contrast (`high_contrast`, read by the
    /// caller) the answer is false: Windows draws its own contrast palette, not the dark one.
    pub fn shouldAppsUseDark(self: Table, high_contrast: bool) bool {
        const api = self.api orelse return false;
        if (high_contrast) return false;
        return api.should_apps_use_dark() != 0;
    }

    pub fn setPreferredAppMode(self: Table, mode: AppMode) void {
        const api = self.api orelse return;
        _ = api.set_preferred_app_mode(@backingInt(mode));
    }

    pub fn allowDarkForWindow(self: Table, hwnd: HWND, allow: bool) void {
        const api = self.api orelse return;
        _ = api.allow_dark_for_window(hwnd, @intFromBool(allow));
    }

    pub fn flushMenuThemes(self: Table) void {
        const api = self.api orelse return;
        api.flush_menu_themes();
    }

    pub fn refreshPolicy(self: Table) void {
        const api = self.api orelse return;
        api.refresh_policy();
    }
};

/// The class a dark control of `kind` takes, or null when it has no dark class (a prism-drawn or colour-hook control, or one with no
/// lever at all). Names are `WidgetKind` tags, so this file takes no dependency on `prism`.
pub fn controlClass(kind: []const u8) ?[:0]const u16 {
    const explorer = [_][]const u8{ "button", "numericupdown", "scrollbar", "tree", "table", "scrollviewer", "listbox", "textarea", "tooltip" };
    for (explorer) |k| if (std.mem.eql(u8, kind, k)) return class_explorer;
    const cfd = [_][]const u8{ "combo", "edit" };
    for (cfd) |k| if (std.mem.eql(u8, kind, k)) return class_cfd;
    return null;
}

// ── the process's own set ──────────────────────────────────────────────────────────────────────────

var live_table: Table = .{ .api = null };
var live_resolved = false;
var live_build: u32 = 0;
var live_killed = false;

const win = if (is_windows) struct {
    const HMODULE = ?*anyopaque;
    const OSVERSIONINFOW = extern struct {
        dwOSVersionInfoSize: u32 = @sizeOf(@This()),
        dwMajorVersion: u32 = 0,
        dwMinorVersion: u32 = 0,
        dwBuildNumber: u32 = 0,
        dwPlatformId: u32 = 0,
        szCSDVersion: [128]u16 = @splat(0),
    };
    const HIGHCONTRASTW = extern struct { cbSize: u32 = @sizeOf(@This()), dwFlags: u32 = 0, lpszDefaultScheme: ?[*:0]u16 = null };
    extern "ntdll" fn RtlGetVersion(*OSVERSIONINFOW) callconv(.winapi) i32;
    extern "kernel32" fn LoadLibraryW([*:0]const u16) callconv(.winapi) HMODULE;
    extern "kernel32" fn GetProcAddress(HMODULE, ?*const anyopaque) callconv(.winapi) ?*const anyopaque;
    extern "kernel32" fn GetEnvironmentVariableW([*:0]const u16, ?[*]u16, u32) callconv(.winapi) u32;
    extern "uxtheme" fn SetWindowTheme(HWND, ?[*:0]const u16, ?[*:0]const u16) callconv(.winapi) i32;
    extern "dwmapi" fn DwmSetWindowAttribute(HWND, u32, *const anyopaque, u32) callconv(.winapi) i32;
    extern "dwmapi" fn DwmGetWindowAttribute(HWND, u32, *anyopaque, u32) callconv(.winapi) i32;
    extern "advapi32" fn RegGetValueW(usize, [*:0]const u16, [*:0]const u16, u32, ?*u32, ?*anyopaque, ?*u32) callconv(.winapi) i32;
    extern "user32" fn SystemParametersInfoW(u32, u32, ?*anyopaque, u32) callconv(.winapi) i32;
} else struct {};

var uxtheme_module: if (is_windows) win.HMODULE else void = if (is_windows) null else {};

fn uxthemeOrdinal(ordinal: u16) ?*const anyopaque {
    if (!is_windows) return null;
    const m = uxtheme_module orelse return null;
    return win.GetProcAddress(m, @ptrFromInt(@as(usize, ordinal))); // MAKEINTRESOURCE(ordinal)
}

/// The OS build number (`RtlGetVersion`, which lies for no manifest: unlike `GetVersionEx`), 0 off Windows.
pub fn buildNumber() u32 {
    if (!is_windows) return 0;
    var vi = win.OSVERSIONINFOW{};
    if (win.RtlGetVersion(&vi) != 0) return 0;
    return vi.dwBuildNumber;
}

/// `PRISM_WIN32_NO_DARKMODE=1`.
pub fn killSwitchSet() bool {
    if (!is_windows) return false;
    var buf: [4]u16 = undefined;
    const n = win.GetEnvironmentVariableW(std.unicode.utf8ToUtf16LeStringLiteral("PRISM_WIN32_NO_DARKMODE"), &buf, buf.len);
    return n == 1 and buf[0] == '1';
}

fn live() Table {
    if (!live_resolved) {
        live_resolved = true;
        if (is_windows) {
            live_build = buildNumber();
            live_killed = killSwitchSet();
            uxtheme_module = win.LoadLibraryW(std.unicode.utf8ToUtf16LeStringLiteral("uxtheme.dll"));
            live_table = .{ .api = resolveApi(live_build, live_killed, uxthemeOrdinal) };
        }
    }
    return live_table;
}

/// Forget what the process resolved, so the next call reads the build, the kill switch and the ordinals again (a test that flips
/// `PRISM_WIN32_NO_DARKMODE`).
pub fn resetForTest() void {
    if (!builtin.is_test) @compileError("resetForTest is for tests");
    live_resolved = false;
    live_table = .{ .api = null };
}

/// The gate passed and the ordinals resolved: dark mode is switched on for this process.
pub fn available() bool {
    return live().available();
}

/// Whether uxtheme exports `ordinal` on this machine: a probe of the module's own export table, not gated by the build or the kill switch
/// (the W1 real-Windows test reads it to check `available()` against the ordinals, so nothing outside this file names an ordinal).
pub fn ordinalPresent(ordinal: u16) bool {
    if (!is_windows) return false;
    _ = live();
    return uxthemeOrdinal(ordinal) != null;
}

/// Is high contrast on (`SPI_GETHIGHCONTRAST`, `HCF_HIGHCONTRASTON`)? Not an ordinal: documented, so not gated.
pub fn highContrast() bool {
    if (!is_windows) return false;
    var hc = win.HIGHCONTRASTW{};
    if (win.SystemParametersInfoW(0x0042, @sizeOf(win.HIGHCONTRASTW), &hc, 0) == 0) return false; // SPI_GETHIGHCONTRAST
    return hc.dwFlags & 1 != 0;
}

/// The user's "Choose your default app mode" setting as the registry holds it: `AppsUseLightTheme` 0 is dark. Missing is light.
/// Not gated (a plain registry read); what the gated `shouldAppsUseDark` is checked against.
pub fn appsUseDarkRegistry() bool {
    if (!is_windows) return false;
    var data: u32 = 1;
    var size: u32 = @sizeOf(u32);
    const rc = win.RegGetValueW(
        0x80000001, // HKEY_CURRENT_USER
        std.unicode.utf8ToUtf16LeStringLiteral("Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize"),
        std.unicode.utf8ToUtf16LeStringLiteral("AppsUseLightTheme"),
        0x10, // RRF_RT_REG_DWORD
        null,
        &data,
        &size,
    );
    return rc == 0 and data == 0;
}

/// Does the OS want dark apps: ordinal 132 when available, else (ordinal absent on a build that has the gate open cannot happen,
/// so this is the closed gate) false. See the module note on `force_dark`. False under high contrast.
pub fn shouldAppsUseDark() bool {
    return live().shouldAppsUseDark(highContrast());
}

pub fn setPreferredAppMode(mode: AppMode) void {
    live().setPreferredAppMode(mode);
}

pub fn allowDarkForWindow(hwnd: HWND, allow: bool) void {
    live().allowDarkForWindow(hwnd, allow);
}

/// After a mode change, so popup menus already created re-theme.
pub fn flushMenuThemes() void {
    live().flushMenuThemes();
}

pub fn refreshPolicy() void {
    live().refreshPolicy();
}

/// The title bar and frame's dark flag (`DWMWA_USE_IMMERSIVE_DARK_MODE`, `titleBarAttr`). Gated by the build number only (and the kill
/// switch), not by the ordinals; a failure is ignored.
pub fn setTitleBar(hwnd: HWND, dark: bool) void {
    if (!is_windows) return;
    _ = live();
    if (live_killed) return;
    const attr = titleBarAttr(live_build) orelse return;
    const v: i32 = @intFromBool(dark);
    _ = win.DwmSetWindowAttribute(hwnd, attr, &v, @sizeOf(i32));
}

/// What the window's dark flag reads back as (attribute 20, then 19), null when neither can be read. Not gated: a read.
pub fn readTitleBar(hwnd: HWND) ?bool {
    if (!is_windows) return null;
    var v: i32 = 0;
    if (win.DwmGetWindowAttribute(hwnd, dwma_dark_new, &v, @sizeOf(i32)) == 0) return v != 0;
    if (win.DwmGetWindowAttribute(hwnd, dwma_dark_old, &v, @sizeOf(i32)) == 0) return v != 0;
    return null;
}

/// Give `hwnd` the dark (or, `dark` false, back the default) visual style of a control of this `kind` (a `WidgetKind` tag name) and
/// allow the window itself to be dark. A kind with no dark class is left alone. A no-op unless `available()`.
pub fn setControlTheme(hwnd: HWND, kind: []const u8, dark: bool) void {
    if (!is_windows or !available()) return;
    const class = controlClass(kind) orelse return;
    allowDarkForWindow(hwnd, dark);
    _ = win.SetWindowTheme(hwnd, if (dark) class.ptr else null, null);
}

// ── tests (host: the gate and the dispatch, over a fake ordinal set) ──────────────────────────────────

const testing = std.testing;

const Fake = struct {
    var calls: u32 = 0;
    var last_mode: i32 = -1;
    var last_allow: i32 = -1;
    var dark_answer: i32 = 0;
    var missing: ?u16 = null;
    var lookups: u32 = 0;

    fn refresh() callconv(.winapi) void {
        calls += 1;
    }
    fn should() callconv(.winapi) i32 {
        calls += 1;
        return dark_answer;
    }
    fn allow(_: HWND, a: i32) callconv(.winapi) i32 {
        calls += 1;
        last_allow = a;
        return 1;
    }
    fn setMode(m: i32) callconv(.winapi) i32 {
        calls += 1;
        last_mode = m;
        return 0;
    }
    fn flush() callconv(.winapi) void {
        calls += 1;
    }
    fn lookup(o: u16) ?*const anyopaque {
        lookups += 1;
        if (missing != null and missing.? == o) return null;
        return switch (o) {
            ord.refresh_policy => &refresh,
            ord.should_apps_use_dark => &should,
            ord.allow_dark_for_window => &allow,
            ord.set_preferred_app_mode => &setMode,
            ord.flush_menu_themes => &flush,
            else => null,
        };
    }
    fn reset() void {
        calls = 0;
        last_mode = -1;
        last_allow = -1;
        dark_answer = 0;
        missing = null;
        lookups = 0;
    }
};

test "win32_darkmode gate: a build at the minimum passes, one below it and the kill switch do not" {
    try testing.expect(gateOpen(min_build, false));
    try testing.expect(gateOpen(26100, false)); // no upper bound
    try testing.expect(gateOpen(99999, false));
    try testing.expect(!gateOpen(min_build - 1, false)); // 17763 (1809): ordinal 135 is a different function
    try testing.expect(!gateOpen(17763, false));
    try testing.expect(!gateOpen(26100, true));
    try testing.expectEqual(@as(u32, 18362), min_build);
}

test "win32_darkmode: below the minimum build or killed, available() is false, nothing is looked up and nothing is called" {
    Fake.reset();
    for ([_]struct { build: u32, killed: bool }{ .{ .build = 17763, .killed = false }, .{ .build = 26100, .killed = true } }) |c| {
        const t = Table{ .api = resolveApi(c.build, c.killed, Fake.lookup) };
        try testing.expect(!t.available());
        t.setPreferredAppMode(.force_dark);
        t.allowDarkForWindow(null, true);
        t.flushMenuThemes();
        t.refreshPolicy();
        Fake.dark_answer = 1;
        try testing.expect(!t.shouldAppsUseDark(false));
    }
    try testing.expectEqual(@as(u32, 0), Fake.lookups);
    try testing.expectEqual(@as(u32, 0), Fake.calls);
}

test "win32_darkmode: any missing ordinal makes the whole set unavailable, each one in turn" {
    for ([_]u16{ ord.refresh_policy, ord.should_apps_use_dark, ord.allow_dark_for_window, ord.set_preferred_app_mode, ord.flush_menu_themes }) |gone| {
        Fake.reset();
        Fake.missing = gone;
        const t = Table{ .api = resolveApi(26100, false, Fake.lookup) };
        try testing.expect(!t.available());
        t.setPreferredAppMode(.allow_dark);
        t.flushMenuThemes();
        try testing.expectEqual(@as(u32, 0), Fake.calls); // a partial set is none: not even the ordinals that did resolve are called
    }
}

test "win32_darkmode: with the build and all ordinals the calls reach the ordinals with the right arguments" {
    Fake.reset();
    const t = Table{ .api = resolveApi(min_build, false, Fake.lookup) };
    try testing.expect(t.available());
    t.setPreferredAppMode(.allow_dark);
    try testing.expectEqual(@as(i32, 1), Fake.last_mode);
    t.setPreferredAppMode(.force_dark);
    try testing.expectEqual(@as(i32, 2), Fake.last_mode);
    t.setPreferredAppMode(.force_light);
    try testing.expectEqual(@as(i32, 3), Fake.last_mode);
    t.setPreferredAppMode(.default);
    try testing.expectEqual(@as(i32, 0), Fake.last_mode);
    t.allowDarkForWindow(null, true);
    try testing.expectEqual(@as(i32, 1), Fake.last_allow);
    t.allowDarkForWindow(null, false);
    try testing.expectEqual(@as(i32, 0), Fake.last_allow);
    const before = Fake.calls;
    t.flushMenuThemes();
    t.refreshPolicy();
    try testing.expectEqual(before + 2, Fake.calls);
    Fake.dark_answer = 1;
    try testing.expect(t.shouldAppsUseDark(false));
    try testing.expect(!t.shouldAppsUseDark(true)); // high contrast: never dark
    Fake.dark_answer = 0;
    try testing.expect(!t.shouldAppsUseDark(false));
}

test "win32_darkmode: the title bar attribute is chosen by the build number alone" {
    try testing.expectEqual(@as(?u32, null), titleBarAttr(17763));
    try testing.expectEqual(@as(?u32, null), titleBarAttr(min_build - 1));
    try testing.expectEqual(@as(?u32, 19), titleBarAttr(min_build));
    try testing.expectEqual(@as(?u32, 19), titleBarAttr(18984));
    try testing.expectEqual(@as(?u32, 20), titleBarAttr(18985));
    try testing.expectEqual(@as(?u32, 20), titleBarAttr(26300));
}

test "win32_darkmode: the dark class per widget kind" {
    // The Explorer family: the controls whose scroll bars, selection or face the class darkens.
    for ([_][]const u8{ "button", "numericupdown", "scrollbar", "tree", "table", "scrollviewer", "listbox", "textarea", "tooltip" }) |k|
        try testing.expectEqualSlices(u16, class_explorer, controlClass(k).?);
    // The combo box and the single-line field: the CFD (combo / field / dropdown) class.
    for ([_][]const u8{ "combo", "edit" }) |k| try testing.expectEqualSlices(u16, class_cfd, controlClass(k).?);
    // No class darkens these (measured on Windows 11 build 26300, W2): the colour hooks, the classic lever or nothing takes them.
    for ([_][]const u8{ "label", "checkbox", "radio", "group", "slider", "progress", "tab", "statusbar", "toolbar", "rebar" }) |k|
        try testing.expect(controlClass(k) == null);
}

test "win32_darkmode: off Windows the module is inert" {
    if (is_windows) return error.SkipZigTest;
    try testing.expect(!available());
    try testing.expect(!shouldAppsUseDark());
    try testing.expect(readTitleBar(null) == null);
    setPreferredAppMode(.force_dark); // does not fault
    setTitleBar(null, true);
    setControlTheme(null, "button", true);
}
