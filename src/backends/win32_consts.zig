//! Every Win32 constant the native projection names, declared once: the WM_/VK_/LVM_/TV/TCN/UDN/TB message, style and notification
//! values and `RECT`. Platform-free, so the helper modules and their host tests (and desktop_verify) share them with win32.zig.
//! Notification codes derive from their `*_FIRST` base the way the TVN/LVN ones do; a misdeclared value fails the test at the foot.

const std = @import("std");
const testing = std.testing;

pub const RECT = extern struct { left: i32, top: i32, right: i32, bottom: i32 };

pub const TME_LEAVE: u32 = 0x00000002;
pub const SPI_GETNONCLIENTMETRICS: u32 = 0x0029; // NONCLIENTMETRICSW
pub const SPI_GETWHEELSCROLLLINES: u32 = 0x0068; // UINT lines per detent; WHEEL_PAGESCROLL (UINT_MAX) means a page
pub const SPI_GETWHEELSCROLLCHARS: u32 = 0x006C; // UINT characters per horizontal detent
pub const CF_UNICODETEXT: u32 = 13;
pub const GMEM_MOVEABLE: u32 = 0x0002;
pub const WS_OVERLAPPEDWINDOW: u32 = 0x00CF0000; // caption + sysmenu + thickframe + min/max box
pub const WS_CHILD: u32 = 0x40000000;
pub const WS_VISIBLE: u32 = 0x10000000;
pub const WS_POPUP: u32 = 0x80000000; // an OWNED top-level surface (Popup/CompletionPopup's shared shell)
pub const WS_CLIPSIBLINGS: u32 = 0x04000000; // exclude sibling windows stacked above this one from its paint
pub const WS_CLIPCHILDREN: u32 = 0x02000000; // parent doesn't paint under child rects → far less flicker
pub const WS_HSCROLL: u32 = 0x00100000; // the window's OWN frame horizontal scrollbar (winuser.h)
pub const WM_SETREDRAW: u32 = 0x000B;
pub const RDW_INVALIDATE: u32 = 0x0001;
pub const RDW_ERASE: u32 = 0x0004;
pub const RDW_ALLCHILDREN: u32 = 0x0080;
pub const RDW_UPDATENOW: u32 = 0x0100;
pub const RDW_FRAME: u32 = 0x0400;
pub const SS_LEFT: u32 = 0x0000; // left-aligned, word-wrapped
pub const SS_LEFTNOWORDWRAP: u32 = 0x000C; // left-aligned, one row clipped (a non-wrapping label, like the cell face)
pub const SS_ETCHEDHORZ: u32 = 0x0010; // the top and bottom edges of the control, etched (EDGE_ETCHED): a horizontal rule when the control is as thick as the edge
pub const SS_ETCHEDVERT: u32 = 0x0011; // the left and right edges, etched: a vertical rule
pub const SM_CXEDGE: i32 = 45; // GetSystemMetrics: the width of a 3D border's one edge
pub const SM_CYEDGE: i32 = 46; // the height of a 3D border's one edge
pub const SS_TYPEMASK: u32 = 0x001F;
pub const GWL_STYLE: i32 = -16;
pub const BS_PUSHBUTTON: u32 = 0x0000;
pub const BS_AUTOCHECKBOX: u32 = 0x0003;
pub const WS_BORDER: u32 = 0x00800000;
pub const ES_LEFT: u32 = 0x0000;
pub const ES_AUTOHSCROLL: u32 = 0x0080;
pub const ES_PASSWORD: u32 = 0x0020; // a masked EDIT: the OS draws the mask, GetWindowTextW still returns the real text
pub const EM_SETPASSWORDCHAR: u32 = 0x00CC; // EDIT: set the mask char (0 clears ES_PASSWORD) at runtime
pub const EM_GETPASSWORDCHAR: u32 = 0x00D2; // EDIT: the mask char (0 when not masked)
pub const ES_MULTILINE: u32 = 0x0004; // a multi-line edit (Enter inserts a newline instead of the default action)
pub const ES_AUTOVSCROLL: u32 = 0x0040; // auto-scroll vertically past the visible bottom as the caret advances
pub const ES_READONLY: u32 = 0x0800; // a read-only edit (EM_SETREADONLY sets and clears it)
pub const EM_SETLIMITTEXT: u32 = 0x00C5; // EDIT: the most UTF-16 units the user can type (WM_SETTEXT is not limited)
pub const EM_GETLIMITTEXT: u32 = 0x00D5;
pub const EM_UNDO: u32 = 0x00C7;
pub const ES_WANTRETURN: u32 = 0x1000; // Enter inserts a newline into the control (instead of a dialog default-button)
pub const EM_SETSEL: u32 = 0x00B1; // EDIT: set the selection/caret (wParam=start, lParam=end; huge = clamp to end)
pub const EM_SCROLL: u32 = 0x00B5; // EDIT: scroll vertically without moving the caret (wParam = SB_PAGEUP/SB_PAGEDOWN — the log-paging verb)
pub const EM_SCROLLCARET: u32 = 0x00B7; // EDIT: scroll the caret into view (the follow-tail pin)
pub const EM_GETFIRSTVISIBLELINE: u32 = 0x00CE; // EDIT: the topmost visible line (read before a text push resets it)
pub const EM_GETLINECOUNT: u32 = 0x00BA; // EDIT: the number of lines (wrapped rows count)
pub const EM_LINESCROLL: u32 = 0x00B6; // EDIT: scroll by lParam lines RELATIVE to the current first line (wParam is the horizontal amount)
pub const WM_GETTEXTLENGTH: u32 = 0x000E; // the text length in UTF-16 units
pub const EM_SETREADONLY: u32 = 0x00CF; // EDIT: set/clear ES_READONLY at runtime (the log stance)
pub const PBM_SETRANGE32: u32 = 0x0406; // commctrl: set the progress range as two i32s (wParam=low, lParam=high)
pub const PBM_SETBARCOLOR: u32 = 0x0409; // WM_USER+9 — lParam = COLORREF (CLR_DEFAULT: the system's); ignored while the bar has a visual style
pub const PBM_SETBKCOLOR: u32 = 0x2001; // CCM_SETBKCOLOR — lParam = COLORREF, likewise
pub const PBM_SETPOS: u32 = 0x0402; // commctrl: set the progress position (wParam=pos)
pub const CW_USEDEFAULT: i32 = @bitCast(@as(u32, 0x80000000));
pub const SW_SHOW: i32 = 5;
pub const SW_HIDE: i32 = 0; // ShowWindow: hide the window (winuser.h SW_HIDE = 0)
pub const WM_DESTROY: u32 = 0x0002;
pub const WM_GETOBJECT: u32 = 0x003D; // UI Automation / MSAA: lParam is the object id (`UiaRootObjectId`)
pub const WM_CLOSE: u32 = 0x0010;
pub const WM_QUIT: u32 = 0x0012;
pub const WM_SIZE: u32 = 0x0005;
pub const WM_SYSCOLORCHANGE: u32 = 0x0015; // (winuser.h) a system colour changed (Control Panel, a high-contrast switch)
pub const WM_SETTINGCHANGE: u32 = 0x001A; // (winuser.h) a system setting changed; lParam "ImmersiveColorSet" for the dark / light switch
pub const WM_THEMECHANGED: u32 = 0x031A; // (winuser.h) the visual style changed
pub const WM_DPICHANGED: u32 = 0x02E0; // (winuser.h) PMv2: this window's DPI changed; lParam = the OS's suggested new window RECT*
pub const WM_COMMAND: u32 = 0x0111;
pub const WM_SETFONT: u32 = 0x0030;
pub const WM_TIMER: u32 = 0x0113;
pub const WM_NOTIFY: u32 = 0x004E; // a common-control notification (NMHDR-carrying; tab strip TCN_*, etc.)
pub const WM_HSCROLL: u32 = 0x0114; // a horizontal scroll/trackbar event (the slider's thumb moved)
pub const BM_SETCHECK: u32 = 0x00F1;
pub const WM_PAINT: u32 = 0x000F; // (winuser.h WM_PAINT = 15) — paint the invalid region (owner-draw children)
pub const WM_ERASEBKGND: u32 = 0x0014; // (winuser.h = 20) — erase the bg; we own-paint, so we swallow it
pub const WM_INITMENUPOPUP: u32 = 0x0117; // (winuser.h = 279) — a popup menu is about to be displayed
pub const WM_MENUSELECT: u32 = 0x011F; // (winuser.h = 287) — the menu cursor moved onto an item: LOWORD(wParam) is its command id, or its POSITION when HIWORD(wParam) carries MF_POPUP; lParam is the containing HMENU. The OS owns a tracked menu's highlight (§3a item 2), so the reconcile folds it back into `ContextMenu.highlight` (§3a item 7)
pub const SW_SHOWNA: i32 = 8; // ShowWindow: show WITHOUT activating — a non-activating overlay surface (§3a item 3)
pub const WM_MOUSEACTIVATE: u32 = 0x0021; // asked before a click activates a window; MA_NOACTIVATE refuses
pub const MA_NOACTIVATE: isize = 3; // "don't activate, and do deliver the click"
pub const WS_EX_TRANSPARENT: u32 = 0x00000020; // painted AFTER the siblings beneath it, which are not clipped out of its paint (winuser.h)
pub const HTTRANSPARENT: isize = -1; // WM_NCHITTEST answer: the hit falls through to the window beneath
pub const WM_NCHITTEST: u32 = 0x0084;
pub const WS_EX_NOACTIVATE: u32 = 0x08000000; // the window never takes foreground activation (winuser.h)
pub const WM_APP: u32 = 0x8000;
pub const WM_ACTIVATE: u32 = 0x0006; // an owned popup shell losing/gaining activation (dismiss-on-focus-loss)
pub const WA_INACTIVE: u16 = 0; // WM_ACTIVATE LOWORD(wParam): the window is being deactivated
pub const WM_KEYDOWN: u32 = 0x0100; // (== WM_KEYFIRST) — a plain LISTBOX fires no notification for Enter, so
pub const WM_KEYUP: u32 = 0x0101; // paired with WM_KEYDOWN for the physical-key edges (`win32_keys.zig`)
pub const WM_KILLFOCUS: u32 = 0x0008; // the top-level window lost the keyboard: every held key is released
pub const VK_SHIFT: usize = 0x10;
pub const VK_CONTROL: usize = 0x11;
pub const VK_MENU: usize = 0x12; // Alt
pub const VK_LWIN: usize = 0x5B;
pub const VK_RWIN: usize = 0x5C;
pub const WM_CHAR: u32 = 0x0102; // translated character input (post-TranslateMessage) — routed to the focus ring
pub const VK_RETURN: usize = 0x0D;
pub const VK_ESCAPE: usize = 0x1B;
pub const VK_PRIOR: usize = 0x21; // PgUp
pub const VK_NEXT: usize = 0x22; // PgDn
pub const VK_END: usize = 0x23;
pub const VK_HOME: usize = 0x24;
pub const VK_LEFT: usize = 0x25;
pub const VK_UP: usize = 0x26;
pub const VK_RIGHT: usize = 0x27;
pub const VK_DOWN: usize = 0x28;
pub const VK_DELETE: usize = 0x2E;
pub const VK_INSERT: usize = 0x2D;
pub const WS_EX_TOOLWINDOW: u32 = 0x00000080; // no taskbar entry / no Alt-Tab slot — a transient flyout shell
pub const TPM_RIGHTBUTTON: u32 = 0x0002; // track right-clicks too (only a menu with `right_button_activates` passes it)
pub const TPM_RETURNCMD: u32 = 0x0100; // block and return the chosen command id instead of posting WM_COMMAND
pub const MF_GRAYED: u32 = 0x00000001; // AppendMenuW/EnableMenuItem: shown but disabled (cap-denied entries)
pub const MB_OK: u32 = 0x00000000;
pub const MB_OKCANCEL: u32 = 0x00000001;
pub const MB_YESNOCANCEL: u32 = 0x00000003;
pub const MB_YESNO: u32 = 0x00000004;
pub const MB_ICONERROR: u32 = 0x00000010; // = MB_ICONHAND / MB_ICONSTOP
pub const MB_ICONQUESTION: u32 = 0x00000020;
pub const MB_ICONWARNING: u32 = 0x00000030; // = MB_ICONEXCLAMATION
pub const MB_ICONINFORMATION: u32 = 0x00000040; // = MB_ICONASTERISK
pub const IDOK: i32 = 1;
pub const IDCANCEL: i32 = 2;
pub const IDYES: i32 = 6;
pub const IDNO: i32 = 7;
pub const BS_AUTORADIOBUTTON: u32 = 0x0009; // a self-managing radio button (mutual exclusion within a group)
pub const BS_GROUPBOX: u32 = 0x0007; // a captioned frame (the title comes from the window text)
pub const WS_GROUP: u32 = 0x00020000; // starts a new control group — bounds an auto-radio mutual-exclusion run
pub const CBS_DROPDOWNLIST: u32 = 0x0003; // a non-editable dropdown (pick from the list, no free text)
pub const WS_VSCROLL: u32 = 0x00200000; // vertical scrollbar (the combo's dropdown list scrolls)
pub const CB_ADDSTRING: u32 = 0x0143; // append an item; returns its index
pub const CB_RESETCONTENT: u32 = 0x014B; // remove all items (sync refill after the model's items changed)
pub const CB_SETCURSEL: u32 = 0x014E; // select item wParam (−1 clears selection)
pub const CB_GETCURSEL: u32 = 0x0147; // returns the selected index (CB_ERR = -1 if none)
pub const CB_GETCOUNT: u32 = 0x0146; // number of list items
pub const CB_GETITEMHEIGHT: u32 = 0x0154; // wParam -1: the selection field's height; 0: one list row's height
pub const EN_CHANGE: u16 = 0x0300; // WM_COMMAND HIWORD notify: an EDIT's text changed (typing OR a SetWindowTextW push)
pub const CBN_SELCHANGE: u16 = 1; // WM_COMMAND HIWORD notify: the combo's selection changed (user-driven)
pub const CBN_DROPDOWN: u16 = 7; // WM_COMMAND HIWORD notify: the combo's list is about to drop down
pub const SWP_NOSIZE: u32 = 0x0001;
pub const SWP_NOMOVE: u32 = 0x0002;
pub const SWP_NOACTIVATE: u32 = 0x0010;
pub const SWP_NOZORDER: u32 = 0x0004;
pub const LBS_NOTIFY: u32 = 0x0001; // send WM_COMMAND on selection change / double-click
pub const LB_ADDSTRING: u32 = 0x0180; // append an item; returns its index
pub const LB_RESETCONTENT: u32 = 0x0184; // remove all items (CompletionPopup shell: repopulate on re-show)
pub const LB_SETCURSEL: u32 = 0x0186; // select item wParam (−1 clears)
pub const LB_GETCURSEL: u32 = 0x0188; // returns the selected index (LB_ERR = -1 if none)
pub const LB_GETCOUNT: u32 = 0x018B; // the number of rows
pub const LB_GETITEMHEIGHT: u32 = 0x01A1; // wParam = index: a row's height in pixels (LB_ERR on failure)
pub const LB_GETITEMRECT: u32 = 0x0198; // lParam = *RECT, wParam = index: the row's rectangle in the listbox client area (LB_ERR if out of range)
pub const LBN_SELCHANGE: u16 = 1; // WM_COMMAND HIWORD notify: the listbox's selection changed (user-driven)
pub const LBN_DBLCLK: u16 = 2; // WM_COMMAND HIWORD notify: the user double-clicked a row (confirm path)
pub const CB_ERR: isize = -1; // CB_GETCURSEL / LB_GETCURSEL "no selection" sentinel (== LB_ERR)
pub const TBM_SETPOS: u32 = 0x0405; // set the thumb position (wParam = redraw bool, lParam = pos)
pub const TBM_SETRANGE: u32 = 0x0406; // set min/max (wParam = redraw, lParam = MAKELONG(min, max))
pub const TBM_GETPOS: u32 = 0x0400; // WM_USER+0 — returns the thumb's current position (after a WM_HSCROLL)
pub const TBS_NOTICKS: u32 = 0x0010; // a COMPACT trackbar: channel + thumb only (the default reserves a tick row that squashes both at one text-row height)
pub const SBS_HORZ: u32 = 0x0000; // horizontal standalone scrollbar (winuser.h)
pub const SBS_VERT: u32 = 0x0001; // vertical standalone scrollbar (winuser.h)
pub const SIF_RANGE: u32 = 0x0001; // nMin and nMax are valid
pub const SIF_PAGE: u32 = 0x0002; // nPage is valid
pub const SIF_POS: u32 = 0x0004; // nPos is valid
pub const SIF_TRACKPOS: u32 = 0x0010; // nTrackPos is valid (read-only; set by OS during thumb drag)
pub const SIF_RANGE_PAGE_POS: u32 = SIF_RANGE | SIF_PAGE | SIF_POS; // the three a SetScrollInfo caller sets together (not the SDK's SIF_ALL, 0x17, which adds SIF_TRACKPOS)
pub const WM_PARENTNOTIFY: u32 = 0x0210; // a child was created/destroyed or took a mouse press (LOWORD(wParam) = the event)
pub const WM_VSCROLL: u32 = 0x0115; // vertical scroll — a vertical scrollbar thumb moved (winuser.h)
pub const GA_ROOT: u32 = 2;
pub const SB_CTL: i32 = 2; // the nBar arg to SetScrollInfo/GetScrollInfo for a standalone scrollbar control
pub const SB_HORZ: i32 = 0; // the nBar arg for a WINDOW'S OWN frame horizontal scrollbar (WS_HSCROLL; winuser.h)
pub const SB_VERT: i32 = 1; // the nBar arg for a WINDOW'S OWN frame vertical scrollbar (WS_VSCROLL; winuser.h)
pub const TCM_FIRST: u32 = 0x1300;
pub const TCM_INSERTITEMW: u32 = TCM_FIRST + 62; // 0x133E — insert a tab with a TCITEMW (the W form)
pub const TCM_GETCURSEL: u32 = TCM_FIRST + 11; // 0x130B — returns the selected tab index (-1 if none)
pub const TCM_SETCURSEL: u32 = TCM_FIRST + 12; // 0x130C — select tab wParam (returns the previous index)
pub const TCIF_TEXT: u32 = 0x0001; // the TCITEMW.pszText field is valid
pub const TCN_FIRST: u32 = @as(u32, 0) -% 550; // (0U - 550) — the tab-control notification base
pub const TCN_SELCHANGE: u32 = TCN_FIRST -% 1; // 0xFFFFFDD9 — the selected tab changed (user clicked a tab)
// SysMonthCal32 (commctrl.h). MCN_FIRST = (0U - 750): the month calendar's notifications count UP from it (MCN_SELCHANGE = FIRST + 1, observed on Windows 11 as the code an arrow key sends).
pub const MCM_GETCURSEL: u32 = 0x1001; // lParam = *SYSTEMTIME: the selected day (TRUE, or FALSE for a multiselect control)
pub const MCM_SETCURSEL: u32 = 0x1002; // lParam = *const SYSTEMTIME: select that day and show its month; sends no notification
pub const MCM_GETMINREQRECT: u32 = 0x1009; // lParam = *RECT: the smallest rect that shows one month (left/top 0)
pub const MCM_SETCOLOR: u32 = 0x100A; // wParam = MCSC_*, lParam = COLORREF: a colour the control draws with
pub const MCM_GETCOLOR: u32 = 0x100B; // wParam = MCSC_*: that colour (CLR_INVALID for a bad index)
pub const MCSC_BACKGROUND: u32 = 0; // the gap between months and behind the control
pub const MCSC_TEXT: u32 = 1; // a day number
pub const MCSC_TITLEBK: u32 = 2; // the title's background
pub const MCSC_TITLETEXT: u32 = 3; // the title's text
pub const MCSC_MONTHBK: u32 = 4; // behind the day grid
pub const MCSC_TRAILINGTEXT: u32 = 5; // the days of the neighbouring months
pub const MCN_FIRST: u32 = @as(u32, 0) -% 750;
pub const MCN_SELCHANGE: u32 = MCN_FIRST +% 1; // 0xFFFFFD13: the selected day (or the shown month) changed by the user
pub const MCN_SELECT: u32 = MCN_FIRST +% 4; // 0xFFFFFD16: the user chose a day (a click, or Enter)
pub const MCS_NOTODAY: u32 = 0x0010; // no "Today" line under the grid
// SysDateTimePick32 (commctrl.h). DTM_FIRST = 0x1000. DTN_DATETIMECHANGE is `DTN_FIRST2 - 6` with DTN_FIRST2 = (0U - 753): verified on the desktop.
pub const DTM_GETSYSTEMTIME: u32 = 0x1001; // lParam = *SYSTEMTIME: GDT_VALID (0), or GDT_NONE (1) when the "none" box is cleared
pub const DTM_SETSYSTEMTIME: u32 = 0x1002; // wParam = GDT_VALID | GDT_NONE, lParam = *const SYSTEMTIME; FALSE if the date is out of range
pub const DTM_SETMCCOLOR: u32 = 0x1006; // wParam = MCSC_*, lParam = COLORREF: a colour of the drop-down month calendar
pub const DTM_GETMCCOLOR: u32 = 0x1007; // wParam = MCSC_*: that colour
pub const DTM_GETMONTHCAL: u32 = 0x1008; // the drop-down SysMonthCal32's HWND (null until it has been created)
pub const DTM_GETIDEALSIZE: u32 = 0x100F; // lParam = *SIZE: the size that fits the control's text (Vista and later)
pub const DTM_SETFORMATW: u32 = 0x1032; // lParam = *const u16 format string (a NUL string restores the style's own)
pub const GDT_VALID: u32 = 0;
pub const GDT_NONE: u32 = 1;
pub const DTS_UPDOWN: u32 = 0x0001; // an up-down spin box in place of the drop-down calendar
pub const DTS_SHOWNONE: u32 = 0x0002; // a check box that clears the value ("no date")
pub const DTS_SHORTDATECENTURYFORMAT: u32 = 0x000C; // the locale's short date with a four-digit year
pub const DTS_TIMEFORMAT: u32 = 0x0009; // the locale's time format (replaced here by "HH:mm")
pub const DTN_FIRST2: u32 = @as(u32, 0) -% 753;
pub const DTN_DROPDOWN: u32 = DTN_FIRST2 -% 1; // 0xFFFFFD0E: the drop-down month calendar is about to show (observed)
pub const DTN_DATETIMECHANGE: u32 = DTN_FIRST2 -% 6; // the user changed the value (NMDATETIMECHANGE)
pub const SBARS_SIZEGRIP: u32 = 0x0100; // a sizing grip at the bottom-right (matches an overlapped window)
pub const CCS_BOTTOM: u32 = 0x00000003; // auto-dock to the parent's bottom edge (the status-bar default)
pub const SB_SETPARTS: u32 = 0x0404; // WM_USER+4 — set the part boundaries: wParam = nParts, lParam = *i32[nParts]
pub const SB_SETTEXTW: u32 = 0x040B; // WM_USER+11 — set part text: wParam = part index (| draw flags), lParam = LPCWSTR
pub const TVS_HASBUTTONS: u32 = 0x0001; // [+]/[-] expand buttons
pub const TVS_HASLINES: u32 = 0x0002; // connecting lines between items
pub const TVS_LINESATROOT: u32 = 0x0004; // lines/buttons at the root level too
pub const TV_FIRST: u32 = 0x1100;
pub const TVM_INSERTITEMW: u32 = TV_FIRST + 50; // 0x1132 — insert a node from a TVINSERTSTRUCTW
pub const TVIF_TEXT: u32 = 0x0001; // the item's pszText is valid
pub const TVIF_CHILDREN: u32 = 0x0040; // the item's cChildren is valid (shows the +/- button for a branch)
pub const LVS_REPORT: u32 = 0x0001; // report (details) view — columns + rows
pub const LVS_SINGLESEL: u32 = 0x0004; // single-row selection
pub const LVS_SHOWSELALWAYS: u32 = 0x0008; // keep the selection visible when focus leaves
pub const LVM_FIRST: u32 = 0x1000;
pub const LVM_INSERTCOLUMNW: u32 = LVM_FIRST + 97; // 0x1061 — insert a column from an LVCOLUMNW
pub const LVM_INSERTITEMW: u32 = LVM_FIRST + 77; // 0x104D — insert a row (subitem 0) from an LVITEMW
pub const LVM_SETITEMTEXTW: u32 = LVM_FIRST + 116; // 0x1074 — set a row's subitem text (columns 1..n)
pub const LVCF_FMT: u32 = 0x0001;
pub const LVCF_WIDTH: u32 = 0x0002;
pub const LVCF_TEXT: u32 = 0x0004;
pub const LVCF_SUBITEM: u32 = 0x0008;
pub const LVIF_TEXT: u32 = 0x0001;
pub const LVM_SETEXTENDEDLISTVIEWSTYLE: u32 = LVM_FIRST + 54; // 0x1036 — wParam mask (0 = all), lParam the LVS_EX_* bits
pub const LVM_GETHEADER: u32 = LVM_FIRST + 31; // 0x101F — returns the listview's embedded SysHeader32 HWND
pub const LVM_SETITEMSTATE: u32 = LVM_FIRST + 43; // 0x102B — set an item's state (we select the cursor row)
pub const LVIS_SELECTED: u32 = 0x0002;
pub const LVIS_FOCUSED: u32 = 0x0001;
pub const LVM_ENSUREVISIBLE: u32 = LVM_FIRST + 19; // 0x1013 — scroll an item into view (wParam row, lParam fPartialOK)
pub const TVN_FIRST: u32 = @as(u32, 0) -% 400; // (UINT)(0U-400U); the tree is created via CreateWindowExW, so the OS sends only the W codes (`TVN_FIRST-51`), never the ANSI TVN_SELCHANGEDA
pub const TVN_SELCHANGEDW: u32 = TVN_FIRST -% 51; // 0xFFFFFE3D — selection changed (new item set), W variant
pub const TVN_ITEMEXPANDINGW: u32 = TVN_FIRST -% 54; // 0xFFFFFE3A — a branch is about to expand/collapse (return nonzero to veto), W variant
pub const LVN_FIRST: u32 = @as(u32, 0) -% 100; // (UINT)(0U-100U)
pub const LVN_ITEMCHANGED: u32 = LVN_FIRST -% 1; // 0xFFFFFF9B — item state changed (selection)
pub const LVIF_STATE: u32 = 0x0008; // NMLISTVIEW.uChanged flag: state changed (selection/focus)
pub const TVIF_LPARAM: u32 = 0x0004; // mask bit: lParam is valid in TVITEMW
pub const NM_CUSTOMDRAW: u32 = 0xFFFFFFF4; // NM_FIRST(0) - 12
pub const CDDS_PREPAINT: u32 = 0x00000001; // about to paint the whole control (the first callback)
pub const CDDS_ITEM: u32 = 0x00010000; // an item-level stage bit (ORed with the paint phase)
pub const CDDS_ITEMPREPAINT: u32 = CDDS_ITEM | CDDS_PREPAINT; // 0x00010001 — about to paint one item/row
pub const CDRF_DODEFAULT: isize = 0x00000000; // let the control paint as it would by default
pub const CDRF_NEWFONT: isize = 0x00000002; // we changed font/colors in the payload — repaint with them
pub const CDRF_SKIPDEFAULT: isize = 0x00000004; // we painted this part ourselves — don't let the control overdraw
pub const CDRF_NOTIFYITEMDRAW: isize = 0x00000020; // also send me the per-item (CDDS_ITEMPREPAINT) callbacks
pub const CDRF_NOTIFYSUBITEMDRAW: isize = 0x00000020;
pub const CDIS_SELECTED: u32 = 0x0001; // NMCUSTOMDRAW.uItemState: the item is selected (commctrl.h CDIS_*)
pub const CDDS_SUBITEM: u32 = 0x00020000; // a sub-item (column) stage bit, ORed with the item paint phase
pub const CDDS_SUBITEMPREPAINT: u32 = CDDS_ITEMPREPAINT | CDDS_SUBITEM; // 0x00030001 — about to paint one column
pub const LVM_GETBKCOLOR: u32 = LVM_FIRST + 0; // 0x1000 — the list's background COLORREF
pub const LVM_SETBKCOLOR: u32 = LVM_FIRST + 1; // 0x1001 — lParam = COLORREF (CLR_NONE: transparent)
pub const LVM_GETTEXTCOLOR: u32 = LVM_FIRST + 35; // 0x1023
pub const LVM_SETTEXTCOLOR: u32 = LVM_FIRST + 36; // 0x1024 — lParam = COLORREF
pub const LVM_GETTEXTBKCOLOR: u32 = LVM_FIRST + 37; // 0x1025
pub const LVM_SETTEXTBKCOLOR: u32 = LVM_FIRST + 38; // 0x1026 — lParam = COLORREF (CLR_NONE: the item's text is drawn transparent)
pub const TVM_SETBKCOLOR: u32 = TV_FIRST + 29; // 0x111D — lParam = COLORREF (-1 / CLR_DEFAULT: the system's)
pub const TVM_SETTEXTCOLOR: u32 = TV_FIRST + 30; // 0x111E
pub const TVM_GETBKCOLOR: u32 = TV_FIRST + 31; // 0x111F
pub const TVM_GETTEXTCOLOR: u32 = TV_FIRST + 32; // 0x1120
pub const CLR_NONE: u32 = 0xFFFFFFFF;
pub const CLR_DEFAULT: u32 = 0xFF000000;
pub const OPAQUE_BK: i32 = 2; // SetBkMode(hdc, OPAQUE) (wingdi.h = 2)
pub const TBCD_THUMB: usize = 0x0002; // the draggable thumb
pub const TBCD_CHANNEL: usize = 0x0003; // the groove the thumb slides in
pub const BI_RGB: u32 = 0; // an uncompressed RGB DIB
pub const DIB_RGB_COLORS: u32 = 0; // bmiColors holds literal RGB (unused for 32bpp BI_RGB)
pub const WM_DRAWITEM: u32 = 0x002B;
pub const ODT_BUTTON: u32 = 4;
pub const ODA_DRAWENTIRE: u32 = 0x0001;
pub const ODS_SELECTED: u32 = 0x0001; // button is pressed (held down)
pub const ODS_DISABLED: u32 = 0x0004;
pub const ODS_FOCUS: u32 = 0x0010; // the button has keyboard focus
pub const BS_OWNERDRAW: u32 = 0x0000000B; // the parent window handles all drawing (winuser.h)
pub const DT_CENTER: u32 = 0x00000001; // center text horizontally
pub const DT_VCENTER: u32 = 0x00000004; // center text vertically within the rect
pub const DT_SINGLELINE: u32 = 0x00000020; // draw on a single line
pub const PS_SOLID: i32 = 0; // solid pen style (wingdi.h)
pub const ICC_LISTVIEW_CLASSES: u32 = 0x0001; // SysListView32 (+ header)
pub const ICC_TREEVIEW_CLASSES: u32 = 0x0002; // SysTreeView32
pub const ICC_BAR_CLASSES: u32 = 0x0004; // toolbar/status bar/trackbar
pub const ICC_TAB_CLASSES: u32 = 0x0008; // SysTabControl32
pub const ICC_DATE_CLASSES: u32 = 0x0100; // SysMonthCal32 and SysDateTimePick32
pub const ICC_UPDOWN_CLASS: u32 = 0x0010; // msctls_updown32 (for the deferred spinner mapping)
pub const WM_USER: u32 = 0x0400; // base for private control messages (winuser.h)
pub const UDM_SETBUDDY: u32 = WM_USER + 105; // 0x0469 — set the buddy HWND (wParam = buddy HWND, lParam = 0)
pub const UDM_SETRANGE32: u32 = WM_USER + 111; // 0x046F — set int32 range (wParam = low, lParam = high)
pub const UDM_SETPOS32: u32 = WM_USER + 113; // 0x0471 — set the position as int32 (wParam = 0, lParam = pos)
pub const UDM_GETPOS32: u32 = WM_USER + 114; // 0x0472 — returns the current int32 position
pub const UDS_SETBUDDYINT: u32 = 0x0002; // auto-write the value into the buddy EDIT as a number string
pub const UDS_ARROWKEYS: u32 = 0x0020; // intercept Up/Down arrow keys and change the value
pub const UDS_ALIGNRIGHT: u32 = 0x0004; // place the spinner to the RIGHT of the buddy
pub const UDN_FIRST: u32 = @as(u32, 0) -% 721; // (0U - 721) — updown notification base
pub const UDN_DELTAPOS: u32 = UDN_FIRST -% 1; // 0xFFFFFD2E — position about to change
pub const BTNS_BUTTON: u32 = 0x0000; // a standard push button (TBSTYLE_BUTTON)
pub const TBSTATE_ENABLED: u8 = 0x04; // the button is enabled (responds to clicks)
pub const TB_BUTTONSTRUCTSIZE: u32 = WM_USER + 30; // 0x041E — MUST send before TB_ADDBUTTONSW
pub const TB_ADDBUTTONSW: u32 = WM_USER + 68; // 0x0444 — add nCount TBBUTTON entries (W: iString is UTF-16; WM_USER+20 is the ANSI TB_ADDBUTTONSA)
pub const TBSTYLE_FLAT: u32 = 0x0800; // flat buttons (no 3D border; modern look)
pub const TBSTYLE_LIST: u32 = 0x1000; // text beside the button bitmap (no bitmap here, just text)
pub const CCS_NODIVIDER: u32 = 0x0040; // suppress the top divider line (cleaner embedded toolbar)
pub const RBS_VARHEIGHT: u32 = 0x0200; // allow bands to have variable heights
pub const RBS_BANDBORDERS: u32 = 0x0400; // draw borders around bands
pub const RBIM_STYLE: u32 = 0x0001; // fStyle field is valid
pub const RBIM_CHILD: u32 = 0x0010; // hwndChild field is valid
pub const RBIM_CHILDSIZE: u32 = 0x0020; // cxMinChild/cyMinChild/cyIntegral are valid
pub const RBIM_SIZE: u32 = 0x0040; // cx (ideal width) field is valid
pub const RBIM_TEXT: u32 = 0x0004; // lpText field is valid
pub const RBBS_CHILDEDGE: u32 = 0x0004; // draw an edge around the top/bottom of the child window
pub const RBBS_GRIPPERALWAYS: u32 = 0x0080; // always draw a gripper for the band (draggable)
pub const RB_INSERTBAND_W: u32 = 0x040A; // WM_USER + 10 — insert a band (W form, commctrl.h)
pub const ICC_COOL_CLASSES: u32 = 0x0400; // commctrl.h — rebar (cool bar) class registration
pub const MF_STRING: u32 = 0x00000000; // a text menu item
pub const MF_POPUP: u32 = 0x00000010; // the item opens a submenu (uIDNewItem is the submenu HMENU)
pub const MF_SEPARATOR: u32 = 0x00000800; // a separator line (uIDNewItem + lpNewItem ignored)
pub const FVIRTKEY: u8 = 0x01; // ACCEL.key is a virtual-key code (not a char)
pub const FALT: u8 = 0x10; // the Alt modifier must be down
pub const COLOR_WINDOW: usize = 5; // window client-area background (white) — standard-control default
pub const COLOR_ACTIVECAPTION: i32 = 2; // the month calendar's default title background (GetSysColor)
pub const COLOR_CAPTIONTEXT: i32 = 9; // its default title text
pub const COLOR_GRAYTEXT: i32 = 17; // its default trailing-day text
pub const COLOR_WINDOWTEXT: i32 = 8; // text in a field (GetSysColor)
pub const COLOR_BTNTEXT: i32 = 18; // text on a face
pub const COLOR_3DSHADOW: usize = 16; // the dark half of a 3D edge (an etched rule's first line)
pub const COLOR_3DHILIGHT: usize = 20; // the lit half (its second line)
pub const COLOR_BTNFACE: usize = 15; // 3D face / dialog + panel background — the correct panel default
pub const IDC_ARROW: usize = 32512;
pub const DEFAULT_GUI_FONT: i32 = 17;
pub const GWLP_USERDATA: i32 = -21;
pub const GWLP_WNDPROC: i32 = -4;
pub const CS_HREDRAW: u32 = 0x0002;
pub const CS_VREDRAW: u32 = 0x0001;
pub const WM_SETCURSOR: u32 = 0x0020;
pub const WM_GETDLGCODE: u32 = 0x0087;
pub const WM_SETFOCUS: u32 = 0x0007;
pub const DLGC_WANTARROWS: isize = 0x0001;
pub const HTCLIENT: usize = 1;
pub const WS_TABSTOP: u32 = 0x00010000;
pub const TVM_DELETEITEM: u32 = TV_FIRST + 1; // 0x1101 — delete an item; hItem = TVI_ROOT/NULL deletes ALL
pub const TVM_GETNEXTITEM: u32 = TV_FIRST + 10; // 0x110A — navigate the tree (wParam = TVGN_* relationship)
pub const TVM_GETITEMW: u32 = TV_FIRST + 62; // 0x113E — read an item (we read TVIF_TEXT into our buffer)
pub const TVM_SETITEMW: u32 = TV_FIRST + 63; // 0x113F — update an item in place (we set TVIF_TEXT)
pub const TVGN_ROOT: usize = 0x0000; // the first root item
pub const TVGN_NEXT: usize = 0x0001; // the next sibling
pub const TVGN_PARENT: usize = 0x0003; // the parent item
pub const TVGN_CHILD: usize = 0x0004; // the first child
pub const TVGN_CARET: usize = 0x0009; // the selected item (TVM_SELECTITEM's wParam to set the selection)
pub const TVM_EXPAND: u32 = TV_FIRST + 2; // 0x1102 — expand/collapse an item (wParam = TVE_*, lParam = hItem)
pub const TVM_SELECTITEM: u32 = TV_FIRST + 11; // 0x110B — select an item (wParam = TVGN_*, lParam = hItem)
pub const TVIF_HANDLE: u32 = 0x0010; // mask bit: hItem identifies the target item for GET/SET
pub const LVM_DELETEITEM: u32 = LVM_FIRST + 8; // 0x1008 — delete a row by index
pub const LVM_GETITEMCOUNT: u32 = LVM_FIRST + 4; // 0x1004 — current row count
pub const LVM_GETITEMTEXTW: u32 = LVM_FIRST + 115; // 0x1073 — read a row's subitem text into our buffer
pub const TCM_ADJUSTRECT: u32 = TCM_FIRST + 40; // 0x1328: wParam FALSE = window rect -> display rect, in place
pub const SW_SHOWNOACTIVATE: i32 = 4; // winuser.h — show without activating/stealing focus
pub const TVM_GETCOUNT: u32 = TV_FIRST + 5; // 0x1105 (probe-only helper message; verified against commctrl.h)
pub const TCM_GETITEMCOUNT: u32 = TCM_FIRST + 4; // 0x1304 (probe-only; verified against commctrl.h)
pub const TB_BUTTONCOUNT: u32 = WM_USER + 24; // 0x0418 (probe-only; verified against commctrl.h)
pub const TB_GETBUTTON: u32 = WM_USER + 23; // 0x0417
pub const TB_GETBUTTONTEXTW: u32 = WM_USER + 75; // commctrl.h
pub const RB_GETBANDCOUNT: u32 = WM_USER + 12; // 0x040C (probe-only; verified against commctrl.h)
pub const GW_HWNDNEXT: u32 = 2;
pub const GW_CHILD: u32 = 5; // the TOPMOST child
pub const GW_HWNDPREV: u32 = 3; // the sibling ABOVE (earlier in z-order): the walk a screen reader's group box lookup makes
pub const LVM_GETSUBITEMRECT: u32 = LVM_FIRST + 56; // 0x1038 — RECT.left = LVIR_*, RECT.top = the subitem
pub const PM_REMOVE: u32 = 1;
pub const GWL_EXSTYLE: i32 = -20;
pub const EM_GETSEL: u32 = 0x00B0;
pub const LB_GETTEXT: u32 = 0x0189;
pub const LB_GETTOPINDEX: u32 = 0x018E;
pub const CB_GETLBTEXT: u32 = 0x0148;
pub const WM_LBUTTONDBLCLK: u32 = 0x0203;
pub const LVM_ISITEMVISIBLE: u32 = LVM_FIRST + 182;
pub const LVM_GETNEXTITEM: u32 = LVM_FIRST + 12;
pub const LVNI_SELECTED: usize = 0x0002;
pub const TVIS_EXPANDED: u32 = 0x0020;
pub const TVIF_STATE: u32 = 0x0008;
pub const WM_GETFONT: u32 = 0x0031;
pub const SB_GETRECT: u32 = 0x040A;
pub const SB_GETPARTS: u32 = 0x0406;
pub const SB_GETTEXTLENGTHW: u32 = 0x040C; // WM_USER+12 — wParam = part; LOWORD of the result = length, HIWORD = draw type
pub const SB_GETTEXTW: u32 = 0x040D; // WM_USER+13 — wParam = part, lParam = LPWSTR buffer
pub const SB_GETTIPTEXTW: u32 = 0x0413; // WM_USER+19 — wParam = MAKEWPARAM(part, cchTip), lParam = LPWSTR buffer
pub const PW_CLIENTONLY: u32 = 1;
pub const PW_RENDERFULLCONTENT: u32 = 2;
pub const TRANSPARENT_BK: i32 = 1; // SetBkMode(hdc, TRANSPARENT): text bg is not painted (wingdi.h = 1)
pub const BM_CLICK: u32 = 0x00F5;
pub const LVM_GETEXTENDEDLISTVIEWSTYLE: u32 = LVM_FIRST + 55;
pub const LVM_HITTEST: u32 = LVM_FIRST + 18;
pub const LVS_EX_FULLROWSELECT: u32 = 0x20;
pub const LVS_EX_DOUBLEBUFFER: u32 = 0x10000;
pub const TTM_GETTEXTW: u32 = 0x0400 + 56;
pub const RB_GETBANDINFO_W: u32 = WM_USER + 28;
pub const WM_CONTEXTMENU: u32 = 0x007B;
pub const LVM_SUBITEMHITTEST: u32 = LVM_FIRST + 57;
pub const LVM_GETITEMRECT: u32 = LVM_FIRST + 14;
pub const LVM_GETITEMSTATE: u32 = LVM_FIRST + 44; // 0x102C — wParam = item, lParam = the LVIS_* mask; returns the state bits in the mask
pub const LVNI_FOCUSED: u32 = 0x0001;
pub const LVIR_BOUNDS: i32 = 0;
pub const TVM_HITTEST: u32 = TV_FIRST + 17;
pub const TVM_GETITEMRECT: u32 = TV_FIRST + 4;
pub const WM_SYSKEYDOWN: u32 = 0x0104;
pub const WM_SYSKEYUP: u32 = 0x0105;
pub const VK_C: usize = 0x43;
pub const WM_CTLCOLORMSGBOX: u32 = 0x0132;
pub const WM_CTLCOLOREDIT: u32 = 0x0133;
pub const WM_CTLCOLORLISTBOX: u32 = 0x0134;
pub const WM_CTLCOLORBTN: u32 = 0x0135;
pub const WM_CTLCOLORDLG: u32 = 0x0136;
pub const WM_CTLCOLORSCROLLBAR: u32 = 0x0137;
pub const WM_CTLCOLORSTATIC: u32 = 0x0138;
pub const WM_DELETEITEM: u32 = 0x002D;
pub const WM_MEASUREITEM: u32 = 0x002C;
pub const WM_VKEYTOITEM: u32 = 0x002E;
pub const WM_CHARTOITEM: u32 = 0x002F;
pub const WM_COMPAREITEM: u32 = 0x0039;
pub const WM_NOTIFYFORMAT: u32 = 0x0055;
pub const WM_MOUSEMOVE: u32 = 0x0200;
pub const WM_LBUTTONDOWN: u32 = 0x0201;
pub const WM_LBUTTONUP: u32 = 0x0202;
pub const WM_RBUTTONDOWN: u32 = 0x0204;
pub const WM_RBUTTONUP: u32 = 0x0205;
pub const WM_MBUTTONDOWN: u32 = 0x0207;
pub const WM_MBUTTONUP: u32 = 0x0208;
pub const WM_MOUSEWHEEL: u32 = 0x020A;
pub const WM_MOUSEHWHEEL: u32 = 0x020E;
pub const WM_CAPTURECHANGED: u32 = 0x0215;
pub const WM_MOUSELEAVE: u32 = 0x02A3;
pub const MK_SHIFT: usize = 0x0004;
pub const MK_CONTROL: usize = 0x0008;
pub const WHEEL_PAGESCROLL: u32 = 0xFFFF_FFFF;
pub const IDC_SIZEWE: usize = 32644;
pub const IDC_SIZENS: usize = 32645;
pub const SB_LINEUP: u16 = 0;
pub const SB_LINEDOWN: u16 = 1;
pub const SB_PAGEUP: u16 = 2;
pub const SB_PAGEDOWN: u16 = 3;
pub const SB_THUMBPOSITION: u16 = 4;
pub const SB_THUMBTRACK: u16 = 5;
pub const SB_TOP: u16 = 6;
pub const SB_BOTTOM: u16 = 7;
pub const SB_ENDSCROLL: u16 = 8;
pub const SBARS_TOOLTIPS: u32 = 0x0800; // commctrl.h: enable per-part tooltips (creation-time style)
pub const SB_GETBORDERS: u32 = 0x0407; // WM_USER+7 — lParam = *i32[3]: horizontal border, vertical border, gap between parts
pub const SB_SETTIPTEXTW: u32 = 0x0411; // WM_USER+17 — wParam = part index, lParam = LPCWSTR tip text
pub const TTS_ALWAYSTIP: u32 = 0x01; // show even when the owner window is inactive
pub const TTS_NOPREFIX: u32 = 0x02; // don't strip '&' mnemonics from the tip text
pub const TTF_TRACK: u32 = 0x0020; // a TRACKING tool: shown/hidden/positioned by the app via TTM_TRACKACTIVATE/TTM_TRACKPOSITION
pub const TTF_ABSOLUTE: u32 = 0x0080; // with TTF_TRACK: use the TTM_TRACKPOSITION point exactly (no repositioning)
pub const TTM_TRACKACTIVATE: u32 = WM_USER + 17; // 0x0411 — wParam: BOOL show/hide, lParam: *TOOLINFOW
pub const TTM_TRACKPOSITION: u32 = WM_USER + 18; // 0x0412 — lParam: MAKELONG(x, y), SCREEN coords
pub const TTM_GETBUBBLESIZE: u32 = WM_USER + 30; // 0x041E — lParam: *TOOLINFOW; returns MAKELONG(width, height) of the tip's bubble
pub const TTM_ADDTOOLW: u32 = WM_USER + 50; // 0x0432 — lParam: *TOOLINFOW
pub const TTM_UPDATETIPTEXTW: u32 = WM_USER + 57; // 0x0439 — lParam: *TOOLINFOW (text + matching id/hwnd)
pub const TVE_COLLAPSE: u32 = 0x0001;
pub const TVE_EXPAND: u32 = 0x0002;
pub const TVE_TOGGLE: u32 = 0x0003;

// The values the Windows headers document, spelled out as literals: a constant misdeclared above (a wrong base, a wrong offset, a
// notification code derived from the wrong *_FIRST) fails here on any host, before it reaches a SendMessage.
test "the derived message and notification values equal the header literals" {
    try testing.expectEqual(@as(u32, 0x1004), LVM_GETITEMCOUNT);
    try testing.expectEqual(@as(u32, 0x110A), TVM_GETNEXTITEM);
    try testing.expectEqual(@as(u32, 0x133E), TCM_INSERTITEMW);
    try testing.expectEqual(@as(u32, 0x0444), TB_ADDBUTTONSW);
    try testing.expectEqual(@as(u32, 0x0469), UDM_SETBUDDY);
    try testing.expectEqual(@as(u32, 0xFFFFFDDA), TCN_FIRST);
    try testing.expectEqual(@as(u32, 0xFFFFFDD9), TCN_SELCHANGE);
    try testing.expectEqual(@as(u32, 0xFFFFFD13), MCN_SELCHANGE);
    try testing.expectEqual(@as(u32, 0xFFFFFD16), MCN_SELECT);
    try testing.expectEqual(@as(u32, 0xFFFFFD09), DTN_DATETIMECHANGE);
    try testing.expectEqual(@as(u32, 0xFFFFFD0E), DTN_DROPDOWN);
    try testing.expectEqual(@as(u32, 0xFFFFFD2F), UDN_FIRST);
    try testing.expectEqual(@as(u32, 0xFFFFFD2E), UDN_DELTAPOS);
    try testing.expectEqual(@as(u32, 0xFFFFFE3D), TVN_SELCHANGEDW);
    try testing.expectEqual(@as(u32, 0xFFFFFE3A), TVN_ITEMEXPANDINGW);
    try testing.expectEqual(@as(u32, 0xFFFFFF9B), LVN_ITEMCHANGED);
}

test "RECT is the four-i32 winuser.h layout" {
    try testing.expectEqual(@as(usize, 16), @sizeOf(RECT));
    try testing.expectEqual(@as(usize, 12), @offsetOf(RECT, "bottom"));
}
