// Win32, common-dialog, GDI and DWM declarations used by golayout.
// Types are declared here rather than pulled from std.os.windows so the whole
// surface the library touches stays explicit and auditable.
const std = @import("std");

pub const HINSTANCE = *opaque {};
pub const HWND = *opaque {};
pub const HDC = *opaque {};
pub const HBITMAP = HGDIOBJ;
pub const HGDIOBJ = *opaque {};
pub const HBRUSH = HGDIOBJ;
pub const HCURSOR = *opaque {};
pub const HICON = *opaque {};
pub const HMENU = *opaque {};
pub const HANDLE = *opaque {};

pub const WPARAM = usize;
pub const LPARAM = isize;
pub const LRESULT = isize;

pub const POINT = extern struct { x: i32, y: i32 };
pub const RECT = extern struct { left: i32, top: i32, right: i32, bottom: i32 };

pub const WNDPROC = *const fn (HWND, u32, WPARAM, LPARAM) callconv(.winapi) LRESULT;

pub const OPENFILENAMEW = extern struct {
    lStructSize: u32,
    hwndOwner: ?HWND,
    hInstance: ?HINSTANCE,
    lpstrFilter: ?[*:0]const u16,
    lpstrCustomFilter: ?[*]u16,
    nMaxCustFilter: u32,
    nFilterIndex: u32,
    lpstrFile: ?[*]u16,
    nMaxFile: u32,
    lpstrFileTitle: ?[*]u16,
    nMaxFileTitle: u32,
    lpstrInitialDir: ?[*:0]const u16,
    lpstrTitle: ?[*:0]const u16,
    Flags: u32,
    nFileOffset: u16,
    nFileExtension: u16,
    lpstrDefExt: ?[*:0]const u16,
    lCustData: LPARAM,
    lpfnHook: ?*anyopaque,
    lpTemplateName: ?[*:0]const u16,
    pvReserved: ?*anyopaque,
    dwReserved: u32,
    FlagsEx: u32,
};

pub const WNDCLASSEXW = extern struct {
    cbSize: u32,
    style: u32,
    lpfnWndProc: WNDPROC,
    cbClsExtra: i32,
    cbWndExtra: i32,
    hInstance: ?HINSTANCE,
    hIcon: ?HICON,
    hCursor: ?HCURSOR,
    hbrBackground: ?HBRUSH,
    lpszMenuName: ?[*:0]const u16,
    lpszClassName: [*:0]const u16,
    hIconSm: ?HICON,
};

pub const MSG = extern struct {
    hwnd: ?HWND,
    message: u32,
    wParam: WPARAM,
    lParam: LPARAM,
    time: u32,
    pt: POINT,
    lPrivate: u32,
};

pub const PAINTSTRUCT = extern struct {
    hdc: ?HDC,
    fErase: i32,
    rcPaint: RECT,
    fRestore: i32,
    fIncUpdate: i32,
    rgbReserved: [32]u8,
};

pub const TRACKMOUSEEVENT = extern struct {
    cbSize: u32,
    dwFlags: u32,
    hwndTrack: HWND,
    dwHoverTime: u32,
};

pub const BITMAPINFOHEADER = extern struct {
    biSize: u32,
    biWidth: i32,
    biHeight: i32,
    biPlanes: u16,
    biBitCount: u16,
    biCompression: u32,
    biSizeImage: u32,
    biXPelsPerMeter: i32,
    biYPelsPerMeter: i32,
    biClrUsed: u32,
    biClrImportant: u32,
};

pub const BITMAPINFO = extern struct {
    bmiHeader: BITMAPINFOHEADER,
    bmiColors: [1]u32,
};

pub const FILETIME = extern struct {
    dwLowDateTime: u32,
    dwHighDateTime: u32,
};

/// Memory counters of a process (Windows 10 1809 and later).
pub const PROCESS_MEMORY_COUNTERS_EX2 = extern struct {
    cb: u32,
    PageFaultCount: u32 = 0,
    PeakWorkingSetSize: usize = 0,
    WorkingSetSize: usize = 0,
    QuotaPeakPagedPoolUsage: usize = 0,
    QuotaPagedPoolUsage: usize = 0,
    QuotaPeakNonPagedPoolUsage: usize = 0,
    QuotaNonPagedPoolUsage: usize = 0,
    PagefileUsage: usize = 0,
    PeakPagefileUsage: usize = 0,
    PrivateUsage: usize = 0,
    PrivateWorkingSetSize: usize = 0,
    SharedCommitUsage: u64 = 0,
};

pub const LARGE_INTEGER = extern struct {
    QuadPart: i64,
};

// Messages and styles.
pub const WM_DESTROY: u32 = 0x0002;
pub const WM_NCDESTROY: u32 = 0x0082;
pub const WM_MOVE: u32 = 0x0003;
pub const WM_SIZE: u32 = 0x0005;
pub const WM_WINDOWPOSCHANGING: u32 = 0x0046;
pub const WM_KILLFOCUS: u32 = 0x0008;
pub const WM_PAINT: u32 = 0x000F;
pub const WM_CLOSE: u32 = 0x0010;
pub const WM_ERASEBKGND: u32 = 0x0014;
pub const WM_SETCURSOR: u32 = 0x0020;
pub const WM_DPICHANGED: u32 = 0x02E0;
pub const WM_KEYDOWN: u32 = 0x0100;
pub const WM_CHAR: u32 = 0x0102;
pub const WM_MOUSEMOVE: u32 = 0x0200;
pub const WM_LBUTTONDOWN: u32 = 0x0201;
pub const WM_LBUTTONUP: u32 = 0x0202;
pub const WM_LBUTTONDBLCLK: u32 = 0x0203;
pub const WM_MOUSEWHEEL: u32 = 0x020A;
pub const WM_CAPTURECHANGED: u32 = 0x0215;
pub const WM_MOUSELEAVE: u32 = 0x02A3;
pub const WM_ENTERSIZEMOVE: u32 = 0x0231;
pub const WM_EXITSIZEMOVE: u32 = 0x0232;
pub const WM_SETTINGCHANGE: u32 = 0x001A;

// Virtual keys.
pub const VK_BACK: u32 = 0x08;
pub const VK_TAB: u32 = 0x09;
pub const VK_RETURN: u32 = 0x0D;
pub const VK_SHIFT: i32 = 0x10;
pub const VK_CONTROL: i32 = 0x11;
pub const VK_MENU: i32 = 0x12;
pub const VK_ESCAPE: u32 = 0x1B;
pub const VK_END: u32 = 0x23;
pub const VK_HOME: u32 = 0x24;
pub const VK_LEFT: u32 = 0x25;
pub const VK_UP: u32 = 0x26;
pub const VK_RIGHT: u32 = 0x27;
pub const VK_DOWN: u32 = 0x28;
pub const VK_DELETE: u32 = 0x2E;

pub const WS_OVERLAPPEDWINDOW: u32 = 0x00CF0000;
pub const CW_USEDEFAULT: i32 = @bitCast(@as(u32, 0x80000000));
pub const SW_SHOW: i32 = 5;
pub const VK_C: u32 = 0x43;
pub const SWP_NOSIZE: u32 = 0x0001;
pub const SWP_NOMOVE: u32 = 0x0002;
pub const SWP_NOZORDER: u32 = 0x0004;
pub const SWP_NOACTIVATE: u32 = 0x0010;
pub const SWP_NOCOPYBITS: u32 = 0x0100;
pub const HWND_BOTTOM: ?HWND = @ptrFromInt(1);
pub const SC_CLOSE: u32 = 0xF060;
pub const MF_BYCOMMAND: u32 = 0x00000000;

pub const WINDOWPOS = extern struct {
    hwnd: HWND,
    hwndInsertAfter: ?HWND,
    x: i32,
    y: i32,
    cx: i32,
    cy: i32,
    flags: u32,
};
pub const PM_REMOVE: u32 = 0x0001;
pub const PM_NOREMOVE: u32 = 0x0000;
pub const IDC_ARROW: usize = 32512;
pub const IDC_IBEAM: usize = 32513;
pub const IDC_SIZEALL: usize = 32646;
pub const IDC_HAND: usize = 32649;
pub const CF_UNICODETEXT: u32 = 13;
pub const GMEM_MOVEABLE: u32 = 0x0002;
pub const TME_LEAVE: u32 = 0x0002;
pub const BLACK_BRUSH: i32 = 4;
pub const SRCCOPY: u32 = 0x00CC0020;
pub const DIB_RGB_COLORS: u32 = 0;
pub const RRF_RT_REG_DWORD: u32 = 0x10;
pub const GENERIC_READ: u32 = 0x80000000;
pub const GENERIC_WRITE: u32 = 0x40000000;
pub const FILE_SHARE_READ: u32 = 0x00000001;
pub const FILE_SHARE_WRITE: u32 = 0x00000002;
pub const CREATE_ALWAYS: u32 = 2;
pub const OPEN_EXISTING: u32 = 3;
pub const FILE_ATTRIBUTE_NORMAL: u32 = 0x00000080;
pub const PAGE_READONLY: u32 = 0x02;
pub const FILE_MAP_READ: u32 = 0x04;
pub const INVALID_HANDLE_VALUE: isize = -1;
pub const CREATE_WAITABLE_TIMER_HIGH_RESOLUTION: u32 = 0x00000002;
pub const TIMER_ALL_ACCESS: u32 = 0x001F0003;
pub const INFINITE: u32 = 0xFFFFFFFF;
pub const MB_OK: u32 = 0x00000000;
pub const MB_ICONERROR: u32 = 0x00000010;
pub const MB_ICONWARNING: u32 = 0x00000030;
pub const HEAP_REALLOC_IN_PLACE_ONLY: u32 = 0x00000010;
pub const LOAD_LIBRARY_SEARCH_SYSTEM32: u32 = 0x00000800;
pub const OFN_NOCHANGEDIR: u32 = 0x00000008;
pub const OFN_ALLOWMULTISELECT: u32 = 0x00000200;
pub const OFN_PATHMUSTEXIST: u32 = 0x00000800;
pub const OFN_FILEMUSTEXIST: u32 = 0x00001000;
pub const OFN_EXPLORER: u32 = 0x00080000;

// user32
pub extern "user32" fn RegisterClassExW(*const WNDCLASSEXW) callconv(.winapi) u16;
pub extern "user32" fn UnregisterClassW([*:0]const u16, ?HINSTANCE) callconv(.winapi) i32;
pub extern "user32" fn CreateWindowExW(u32, [*:0]const u16, [*:0]const u16, u32, i32, i32, i32, i32, ?HWND, ?HMENU, ?HINSTANCE, ?*anyopaque) callconv(.winapi) ?HWND;
pub extern "user32" fn DestroyWindow(HWND) callconv(.winapi) i32;
pub extern "user32" fn DefWindowProcW(HWND, u32, WPARAM, LPARAM) callconv(.winapi) LRESULT;
pub extern "user32" fn ShowWindow(HWND, i32) callconv(.winapi) i32;
pub extern "user32" fn UpdateWindow(HWND) callconv(.winapi) i32;
pub extern "user32" fn GetMessageW(*MSG, ?HWND, u32, u32) callconv(.winapi) i32;
pub extern "user32" fn PeekMessageW(*MSG, ?HWND, u32, u32, u32) callconv(.winapi) i32;
pub extern "user32" fn TranslateMessage(*const MSG) callconv(.winapi) i32;
pub extern "user32" fn DispatchMessageW(*const MSG) callconv(.winapi) LRESULT;
pub extern "user32" fn PostQuitMessage(i32) callconv(.winapi) void;
pub extern "user32" fn PostMessageW(HWND, u32, WPARAM, LPARAM) callconv(.winapi) i32;
pub extern "user32" fn LoadCursorW(?HINSTANCE, usize) callconv(.winapi) ?HCURSOR;
pub extern "user32" fn SetCursor(?HCURSOR) callconv(.winapi) ?HCURSOR;
pub extern "user32" fn GetClientRect(HWND, *RECT) callconv(.winapi) i32;
pub extern "user32" fn GetActiveWindow() callconv(.winapi) ?HWND;
pub extern "user32" fn GetForegroundWindow() callconv(.winapi) ?HWND;
pub extern "user32" fn GetWindowThreadProcessId(HWND, ?*u32) callconv(.winapi) u32;
pub extern "user32" fn IsWindowVisible(HWND) callconv(.winapi) i32;
pub extern "user32" fn IsWindow(?HWND) callconv(.winapi) i32;
pub extern "user32" fn EnumThreadWindows(u32, *const fn (HWND, LPARAM) callconv(.winapi) i32, LPARAM) callconv(.winapi) i32;
pub extern "user32" fn GetDC(HWND) callconv(.winapi) ?HDC;
pub extern "user32" fn ReleaseDC(HWND, HDC) callconv(.winapi) i32;
pub extern "user32" fn BeginPaint(HWND, *PAINTSTRUCT) callconv(.winapi) ?HDC;
pub extern "user32" fn EndPaint(HWND, *const PAINTSTRUCT) callconv(.winapi) i32;
pub extern "user32" fn InvalidateRect(HWND, ?*const RECT, i32) callconv(.winapi) i32;
pub extern "user32" fn SetWindowPos(HWND, ?HWND, i32, i32, i32, i32, u32) callconv(.winapi) i32;
pub const HMONITOR = *opaque {};
pub const MONITOR_DEFAULTTONEAREST: u32 = 2;
pub const MONITORINFO = extern struct { cbSize: u32 = @sizeOf(MONITORINFO), rcMonitor: RECT = std.mem.zeroes(RECT), rcWork: RECT = std.mem.zeroes(RECT), dwFlags: u32 = 0 };
pub extern "user32" fn MonitorFromWindow(HWND, u32) callconv(.winapi) ?HMONITOR;
pub extern "user32" fn GetMonitorInfoW(HMONITOR, *MONITORINFO) callconv(.winapi) i32;
pub const MONITORINFOEXW = extern struct { info: MONITORINFO = .{ .cbSize = @sizeOf(MONITORINFOEXW) }, szDevice: [32]u16 = [_]u16{0} ** 32 };
pub extern "user32" fn EnumDisplaySettingsW(?[*:0]const u16, u32, *[220]u8) callconv(.winapi) i32;

/// The refresh rate (Hz) of the monitor that shows most of `hwnd`, as its current display mode
/// gives it; 60 when it can't be read. A rate Windows rounds down (59 for 59.94 Hz, 143 for
/// 143.9 Hz) comes back as the rate it stands for, so a frame period built on it never runs slower
/// than the screen.
pub fn monitorRefreshHz(hwnd: HWND) u32 {
    const mon = MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST) orelse return 60;
    var mi = MONITORINFOEXW{};
    // The extended record starts with MONITORINFO; its cbSize asks for the device name too.
    if (GetMonitorInfoW(mon, @ptrCast(&mi)) == 0) return 60;
    mi.szDevice[31] = 0;
    // DEVMODEW: dmSize at byte 68, dmDisplayFrequency at byte 184.
    var dm = [_]u8{0} ** 220;
    std.mem.writeInt(u16, dm[68..70], 220, .little);
    if (EnumDisplaySettingsW(@ptrCast(&mi.szDevice), 0xFFFFFFFF, &dm) == 0) return 60; // ENUM_CURRENT_SETTINGS
    const hz = std.mem.readInt(u32, dm[184..188], .little);
    if (hz <= 1) return 60; // 0 and 1 mean the hardware's default
    return switch (hz) {
        23, 29, 47, 59, 71, 74, 89, 99, 119, 143, 164, 179, 239 => hz + 1,
        else => hz,
    };
}
pub extern "user32" fn SetWindowLongPtrW(HWND, i32, isize) callconv(.winapi) isize;
pub extern "user32" fn GetWindowLongPtrW(HWND, i32) callconv(.winapi) isize;
pub extern "user32" fn SetWindowTextW(HWND, [*:0]const u16) callconv(.winapi) i32;
pub extern "user32" fn AdjustWindowRectEx(*RECT, u32, i32, u32) callconv(.winapi) i32;
pub extern "user32" fn SetCapture(HWND) callconv(.winapi) ?HWND;
pub extern "user32" fn ReleaseCapture() callconv(.winapi) i32;
pub extern "user32" fn TrackMouseEvent(*TRACKMOUSEEVENT) callconv(.winapi) i32;
pub extern "user32" fn GetDpiForWindow(HWND) callconv(.winapi) u32;
pub extern "user32" fn GetDpiForSystem() callconv(.winapi) u32;
pub extern "user32" fn SetProcessDpiAwarenessContext(isize) callconv(.winapi) i32;
pub extern "user32" fn MessageBoxW(?HWND, [*:0]const u16, [*:0]const u16, u32) callconv(.winapi) i32;
pub extern "user32" fn GetKeyState(i32) callconv(.winapi) i16;
pub extern "user32" fn OpenClipboard(?HWND) callconv(.winapi) i32;
pub extern "user32" fn CloseClipboard() callconv(.winapi) i32;
pub extern "user32" fn EmptyClipboard() callconv(.winapi) i32;
pub extern "user32" fn GetClipboardData(u32) callconv(.winapi) ?HANDLE;
pub extern "user32" fn SetClipboardData(u32, HANDLE) callconv(.winapi) ?HANDLE;
pub extern "user32" fn GetSystemMenu(HWND, i32) callconv(.winapi) ?HMENU;
pub extern "user32" fn DeleteMenu(HMENU, u32, u32) callconv(.winapi) i32;
pub const WINDOWPLACEMENT = extern struct {
    length: u32 = @sizeOf(WINDOWPLACEMENT),
    flags: u32 = 0,
    showCmd: u32 = 0,
    ptMinPosition: POINT = .{ .x = 0, .y = 0 },
    ptMaxPosition: POINT = .{ .x = 0, .y = 0 },
    rcNormalPosition: RECT = .{ .left = 0, .top = 0, .right = 0, .bottom = 0 },
};
pub const SW_HIDE: i32 = 0;
pub const SW_SHOWMAXIMIZED: i32 = 3;
pub const SW_SHOWMINNOACTIVE: i32 = 7;
pub const SWP_SHOWWINDOW: u32 = 0x0040;
pub const WPF_RESTORETOMAXIMIZED: u32 = 0x0002;
pub const GWL_EXSTYLE: i32 = -20;
pub const GWLP_WNDPROC: i32 = -4;
pub const WS_EX_LAYERED: u32 = 0x00080000;
pub const LWA_ALPHA: u32 = 0x00000002;
pub const WM_TIMER: u32 = 0x0113;
pub const WM_APP: u32 = 0x8000;
pub extern "user32" fn GetWindowPlacement(HWND, *WINDOWPLACEMENT) callconv(.winapi) i32;
pub extern "user32" fn SetWindowPlacement(HWND, *const WINDOWPLACEMENT) callconv(.winapi) i32;
pub extern "user32" fn IsZoomed(HWND) callconv(.winapi) i32;
pub extern "user32" fn IsIconic(HWND) callconv(.winapi) i32;
pub extern "user32" fn SetTimer(?HWND, usize, u32, ?*const anyopaque) callconv(.winapi) usize;
pub extern "user32" fn KillTimer(?HWND, usize) callconv(.winapi) i32;
pub extern "user32" fn SetLayeredWindowAttributes(HWND, u32, u8, u32) callconv(.winapi) i32;
pub extern "user32" fn AttachThreadInput(u32, u32, i32) callconv(.winapi) i32;
pub const ThreadProc = *const fn (?*anyopaque) callconv(.winapi) u32;
pub extern "kernel32" fn CreateThread(?*anyopaque, usize, ThreadProc, ?*anyopaque, u32, ?*u32) callconv(.winapi) ?HANDLE;
pub extern "kernel32" fn Sleep(u32) callconv(.winapi) void;

// gdi32
pub extern "gdi32" fn CreateCompatibleDC(?HDC) callconv(.winapi) ?HDC;
pub extern "gdi32" fn CreateDIBSection(?HDC, *const BITMAPINFO, u32, *?*anyopaque, ?HANDLE, u32) callconv(.winapi) ?HBITMAP;
pub extern "gdi32" fn SelectObject(HDC, ?HGDIOBJ) callconv(.winapi) ?HGDIOBJ;
pub extern "gdi32" fn DeleteObject(?HGDIOBJ) callconv(.winapi) i32;
pub extern "gdi32" fn DeleteDC(HDC) callconv(.winapi) i32;
pub extern "gdi32" fn BitBlt(HDC, i32, i32, i32, i32, ?HDC, i32, i32, u32) callconv(.winapi) i32;
pub extern "gdi32" fn GetStockObject(i32) callconv(.winapi) ?HGDIOBJ;

// dwmapi
pub extern "dwmapi" fn DwmFlush() callconv(.winapi) i32;
pub extern "dwmapi" fn DwmSetWindowAttribute(HWND, u32, *const anyopaque, u32) callconv(.winapi) i32;

// advapi32
pub extern "advapi32" fn RegGetValueW(usize, [*:0]const u16, [*:0]const u16, u32, ?*anyopaque, ?*anyopaque, ?*u32) callconv(.winapi) i32;

// comdlg32
pub extern "comdlg32" fn GetOpenFileNameW(*OPENFILENAMEW) callconv(.winapi) i32;

// kernel32
pub extern "kernel32" fn GetModuleHandleW(?[*:0]const u16) callconv(.winapi) ?HINSTANCE;
pub extern "kernel32" fn GetModuleHandleExW(u32, ?*const anyopaque, *?HINSTANCE) callconv(.winapi) i32;
pub extern "kernel32" fn OutputDebugStringW([*:0]const u16) callconv(.winapi) void;
pub extern "kernel32" fn GetModuleFileNameW(?HINSTANCE, [*]u16, u32) callconv(.winapi) u32;
pub extern "kernel32" fn SetThreadErrorMode(u32, ?*u32) callconv(.winapi) i32;
pub extern "kernel32" fn GetFileAttributesW([*:0]const u16) callconv(.winapi) u32;
pub const WIN32_FILE_ATTRIBUTE_DATA = extern struct {
    dwFileAttributes: u32,
    ftCreationTime: FILETIME,
    ftLastAccessTime: FILETIME,
    ftLastWriteTime: FILETIME,
    nFileSizeHigh: u32,
    nFileSizeLow: u32,
};
/// GetFileExInfoStandard
pub extern "kernel32" fn GetFileAttributesExW([*:0]const u16, i32, *WIN32_FILE_ATTRIBUTE_DATA) callconv(.winapi) i32;
pub extern "kernel32" fn MoveFileExW([*:0]const u16, [*:0]const u16, u32) callconv(.winapi) i32;
pub extern "kernel32" fn DeleteFileW([*:0]const u16) callconv(.winapi) i32;
pub extern "kernel32" fn CopyFileW([*:0]const u16, [*:0]const u16, i32) callconv(.winapi) i32;
pub extern "kernel32" fn CreateDirectoryW([*:0]const u16, ?*anyopaque) callconv(.winapi) i32;
pub extern "kernel32" fn RemoveDirectoryW([*:0]const u16) callconv(.winapi) i32;
pub extern "kernel32" fn SetFileAttributesW([*:0]const u16, u32) callconv(.winapi) i32;
pub extern "kernel32" fn FlushFileBuffers(HANDLE) callconv(.winapi) i32;
pub const FILE_ATTRIBUTE_HIDDEN: u32 = 0x2;
pub const FILE_ATTRIBUTE_DIRECTORY: u32 = 0x10;
pub const INVALID_FILE_ATTRIBUTES: u32 = 0xFFFFFFFF;
pub const WIN32_FIND_DATAW = extern struct {
    dwFileAttributes: u32,
    ftCreationTime: FILETIME,
    ftLastAccessTime: FILETIME,
    ftLastWriteTime: FILETIME,
    nFileSizeHigh: u32,
    nFileSizeLow: u32,
    dwReserved0: u32,
    dwReserved1: u32,
    cFileName: [260]u16,
    cAlternateFileName: [14]u16,
};
pub extern "kernel32" fn FindFirstFileW([*:0]const u16, *WIN32_FIND_DATAW) callconv(.winapi) isize;
pub extern "kernel32" fn FindNextFileW(isize, *WIN32_FIND_DATAW) callconv(.winapi) i32;
pub extern "kernel32" fn FindClose(isize) callconv(.winapi) i32;
pub extern "kernel32" fn CreateMutexW(?*anyopaque, i32, [*:0]const u16) callconv(.winapi) ?HANDLE;
pub extern "kernel32" fn ReleaseMutex(HANDLE) callconv(.winapi) i32;
pub extern "kernel32" fn GetTickCount64() callconv(.winapi) u64;
pub extern "kernel32" fn GetCommandLineW() callconv(.winapi) [*:0]const u16;
pub extern "kernel32" fn OpenProcess(u32, i32, u32) callconv(.winapi) ?HANDLE;
pub const SYNCHRONIZE: u32 = 0x00100000;
pub const STARTUPINFOW = extern struct {
    cb: u32 = @sizeOf(STARTUPINFOW),
    lpReserved: ?[*:0]u16 = null,
    lpDesktop: ?[*:0]u16 = null,
    lpTitle: ?[*:0]u16 = null,
    dwX: u32 = 0,
    dwY: u32 = 0,
    dwXSize: u32 = 0,
    dwYSize: u32 = 0,
    dwXCountChars: u32 = 0,
    dwYCountChars: u32 = 0,
    dwFillAttribute: u32 = 0,
    dwFlags: u32 = 0,
    wShowWindow: u16 = 0,
    cbReserved2: u16 = 0,
    lpReserved2: ?*u8 = null,
    hStdInput: ?HANDLE = null,
    hStdOutput: ?HANDLE = null,
    hStdError: ?HANDLE = null,
};
pub const PROCESS_INFORMATION = extern struct {
    hProcess: ?HANDLE = null,
    hThread: ?HANDLE = null,
    dwProcessId: u32 = 0,
    dwThreadId: u32 = 0,
};
pub extern "kernel32" fn CreateProcessW(?[*:0]const u16, ?[*:0]u16, ?*anyopaque, ?*anyopaque, i32, u32, ?*anyopaque, ?[*:0]const u16, *STARTUPINFOW, *PROCESS_INFORMATION) callconv(.winapi) i32;
pub extern "kernel32" fn GetLastError() callconv(.winapi) u32;
pub extern "kernel32" fn GetCurrentProcess() callconv(.winapi) HANDLE;
pub extern "kernel32" fn GetCurrentProcessId() callconv(.winapi) u32;
pub extern "kernel32" fn GetCurrentThreadId() callconv(.winapi) u32;
pub extern "kernel32" fn GetProcessTimes(HANDLE, *FILETIME, *FILETIME, *FILETIME, *FILETIME) callconv(.winapi) i32;
pub extern "kernel32" fn GetSystemTimePreciseAsFileTime(*FILETIME) callconv(.winapi) void;
pub extern "kernel32" fn K32GetProcessMemoryInfo(HANDLE, *PROCESS_MEMORY_COUNTERS_EX2, u32) callconv(.winapi) i32;
pub extern "kernel32" fn QueryPerformanceCounter(*i64) callconv(.winapi) i32;
pub extern "kernel32" fn QueryPerformanceFrequency(*i64) callconv(.winapi) i32;
pub extern "kernel32" fn CloseHandle(HANDLE) callconv(.winapi) i32;
pub extern "kernel32" fn CreateFileW([*:0]const u16, u32, u32, ?*anyopaque, u32, u32, ?HANDLE) callconv(.winapi) isize;
pub extern "kernel32" fn ReadFile(HANDLE, [*]u8, u32, *u32, ?*anyopaque) callconv(.winapi) i32;
pub extern "kernel32" fn WriteFile(HANDLE, [*]const u8, u32, *u32, ?*anyopaque) callconv(.winapi) i32;
pub extern "kernel32" fn GetFileSizeEx(HANDLE, *LARGE_INTEGER) callconv(.winapi) i32;
pub extern "kernel32" fn CreateFileMappingW(HANDLE, ?*anyopaque, u32, u32, u32, ?[*:0]const u16) callconv(.winapi) ?HANDLE;
pub extern "kernel32" fn MapViewOfFile(HANDLE, u32, u32, u32, usize) callconv(.winapi) ?*anyopaque;
pub extern "kernel32" fn UnmapViewOfFile(*const anyopaque) callconv(.winapi) i32;
pub extern "kernel32" fn CreateWaitableTimerExW(?*anyopaque, ?[*:0]const u16, u32, u32) callconv(.winapi) ?HANDLE;
pub extern "kernel32" fn SetWaitableTimer(HANDLE, *const i64, i32, ?*anyopaque, ?*anyopaque, i32) callconv(.winapi) i32;
pub extern "kernel32" fn CreateEventW(?*anyopaque, i32, i32, ?[*:0]const u16) callconv(.winapi) ?HANDLE;
pub extern "kernel32" fn SetEvent(HANDLE) callconv(.winapi) i32;
pub extern "kernel32" fn WaitForSingleObject(HANDLE, u32) callconv(.winapi) u32;
pub extern "kernel32" fn WaitForMultipleObjects(u32, [*]const HANDLE, i32, u32) callconv(.winapi) u32;
pub extern "kernel32" fn GetEnvironmentVariableW([*:0]const u16, ?[*]u16, u32) callconv(.winapi) u32;
pub extern "kernel32" fn SetEnvironmentVariableW([*:0]const u16, ?[*:0]const u16) callconv(.winapi) i32;
pub extern "kernel32" fn GetProcessHeap() callconv(.winapi) ?HANDLE;
pub extern "kernel32" fn HeapAlloc(HANDLE, u32, usize) callconv(.winapi) ?*anyopaque;
pub extern "kernel32" fn HeapReAlloc(HANDLE, u32, *anyopaque, usize) callconv(.winapi) ?*anyopaque;
pub extern "kernel32" fn HeapFree(HANDLE, u32, *anyopaque) callconv(.winapi) i32;
pub extern "kernel32" fn ExitProcess(u32) callconv(.winapi) noreturn;
pub extern "kernel32" fn TerminateProcess(HANDLE, u32) callconv(.winapi) i32;
pub extern "kernel32" fn GlobalAlloc(u32, usize) callconv(.winapi) ?HANDLE;
pub extern "kernel32" fn GlobalFree(HANDLE) callconv(.winapi) ?HANDLE;
pub extern "kernel32" fn GlobalLock(HANDLE) callconv(.winapi) ?*anyopaque;
pub extern "kernel32" fn GlobalUnlock(HANDLE) callconv(.winapi) i32;
pub extern "kernel32" fn LoadLibraryW([*:0]const u16) callconv(.winapi) ?HINSTANCE;
pub extern "kernel32" fn LoadLibraryExW([*:0]const u16, ?HANDLE, u32) callconv(.winapi) ?HINSTANCE;
pub extern "kernel32" fn GetProcAddress(HINSTANCE, [*:0]const u8) callconv(.winapi) ?*anyopaque;
pub extern "kernel32" fn FreeLibrary(HINSTANCE) callconv(.winapi) i32;
pub extern "kernel32" fn AllocConsole() callconv(.winapi) i32;
pub extern "kernel32" fn FreeConsole() callconv(.winapi) i32;
pub extern "kernel32" fn GetConsoleWindow() callconv(.winapi) ?HWND;
pub extern "kernel32" fn SetConsoleTitleW([*:0]const u16) callconv(.winapi) i32;
pub extern "kernel32" fn SetConsoleCtrlHandler(?*const fn (u32) callconv(.winapi) i32, i32) callconv(.winapi) i32;
pub extern "kernel32" fn WriteConsoleW(HANDLE, [*]const u16, u32, ?*u32, ?*anyopaque) callconv(.winapi) i32;
pub extern "kernel32" fn ReadConsoleW(HANDLE, [*]u16, u32, *u32, ?*anyopaque) callconv(.winapi) i32;
pub const COORD = extern struct { X: i16, Y: i16 };
pub const SMALL_RECT = extern struct { Left: i16, Top: i16, Right: i16, Bottom: i16 };
pub const CONSOLE_SCREEN_BUFFER_INFO = extern struct {
    dwSize: COORD,
    dwCursorPosition: COORD,
    wAttributes: u16,
    srWindow: SMALL_RECT,
    dwMaximumWindowSize: COORD,
};
pub extern "kernel32" fn GetConsoleScreenBufferInfo(HANDLE, *CONSOLE_SCREEN_BUFFER_INFO) callconv(.winapi) i32;
pub extern "kernel32" fn SetConsoleCursorPosition(HANDLE, COORD) callconv(.winapi) i32;
pub extern "kernel32" fn SetConsoleScreenBufferSize(HANDLE, COORD) callconv(.winapi) i32;
pub extern "kernel32" fn FillConsoleOutputCharacterW(HANDLE, u16, u32, COORD, *u32) callconv(.winapi) i32;

pub const EXCEPTION_RECORD = extern struct {
    ExceptionCode: u32,
    ExceptionFlags: u32,
    ExceptionRecord: ?*EXCEPTION_RECORD,
    ExceptionAddress: ?*anyopaque,
    NumberParameters: u32,
    ExceptionInformation: [15]usize,
};
pub const EXCEPTION_POINTERS = extern struct {
    ExceptionRecord: *EXCEPTION_RECORD,
    ContextRecord: ?*anyopaque,
};
pub const EXCEPTION_EXECUTE_HANDLER: i32 = 1;
pub const TopLevelExceptionFilter = *const fn (*EXCEPTION_POINTERS) callconv(.winapi) i32;
pub extern "kernel32" fn SetUnhandledExceptionFilter(?TopLevelExceptionFilter) callconv(.winapi) ?TopLevelExceptionFilter;

/// Reads UTF-8 text from the Windows clipboard. Caller frees returned slice.
pub fn getClipboardUtf8(a: std.mem.Allocator) ?[]u8 {
    if (OpenClipboard(null) == 0) return null;
    defer _ = CloseClipboard();
    const h = GetClipboardData(CF_UNICODETEXT) orelse return null;
    const ptr = GlobalLock(h) orelse return null;
    defer _ = GlobalUnlock(h);
    const wptr: [*:0]const u16 = @ptrCast(@alignCast(ptr));
    const wslice = std.mem.span(wptr);
    return std.unicode.utf16LeToUtf8Alloc(a, wslice) catch null;
}

/// Writes UTF-8 text to the Windows clipboard as CF_UNICODETEXT.
pub fn setClipboardUtf8(a: std.mem.Allocator, text: []const u8) bool {
    const wslice = std.unicode.utf8ToUtf16LeAllocZ(a, text) catch return false;
    defer a.free(wslice);
    const byte_len = (wslice.len + 1) * @sizeOf(u16);
    const h = GlobalAlloc(GMEM_MOVEABLE, byte_len) orelse return false;
    var transferred = false;
    defer {
        if (!transferred) _ = GlobalFree(h);
    }
    const dst = GlobalLock(h) orelse return false;
    const dst_u16: [*]u16 = @ptrCast(@alignCast(dst));
    @memcpy(dst_u16[0 .. wslice.len + 1], wslice[0 .. wslice.len + 1]);
    _ = GlobalUnlock(h);
    if (OpenClipboard(null) == 0) return false;
    defer _ = CloseClipboard();
    if (EmptyClipboard() == 0) return false;
    if (SetClipboardData(CF_UNICODETEXT, h) == null) return false;
    transferred = true;
    return true;
}

/// Opens or truncates a file for writing using a UTF-16 path directly,
/// avoiding std.os.windows.sliceToPrefixedFileW's 64 KB PathSpace return values.
pub fn createFileWriteW(path_w: [*:0]const u16) ?HANDLE {
    const raw = CreateFileW(path_w, GENERIC_WRITE, FILE_SHARE_READ, null, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, null);
    if (raw == INVALID_HANDLE_VALUE) return null;
    return @ptrFromInt(@as(usize, @bitCast(raw)));
}

/// Writes the full byte slice to a Win32 file handle, ignoring partial-write splits.
pub fn writeAllHandle(h: HANDLE, bytes: []const u8) void {
    var off: usize = 0;
    while (off < bytes.len) {
        const chunk: u32 = @intCast(@min(bytes.len - off, 1 << 24));
        var written: u32 = 0;
        if (WriteFile(h, bytes.ptr + off, chunk, &written, null) == 0 or written == 0) return;
        off += written;
    }
}

/// Lightweight thread-safe allocator backed directly by the Win32 process heap.
/// On 64-bit Windows HeapAlloc/HeapReAlloc always provide 16-byte alignment;
/// over-aligned requests store the raw base pointer immediately before the
/// returned address.
pub const heap_allocator = std.mem.Allocator{
    .ptr = undefined,
    .vtable = &win_heap_vtable,
};

const win_heap_vtable = std.mem.Allocator.VTable{
    .alloc = winHeapAlloc,
    .resize = winHeapResize,
    .remap = winHeapRemap,
    .free = winHeapFree,
};

const win_heap_align: usize = if (@sizeOf(usize) >= 8) 16 else 8;

fn winHeapAlloc(_: *anyopaque, len: usize, alignment: std.mem.Alignment, _: usize) ?[*]u8 {
    const heap = GetProcessHeap() orelse return null;
    const align_bytes = alignment.toByteUnits();
    if (align_bytes <= win_heap_align) {
        const p = HeapAlloc(heap, 0, len) orelse return null;
        return @ptrCast(p);
    }
    const extra = align_bytes - 1 + @sizeOf(usize);
    const total = std.math.add(usize, len, extra) catch return null;
    const raw = HeapAlloc(heap, 0, total) orelse return null;
    const raw_addr = @intFromPtr(raw);
    const aligned_addr = std.mem.alignForward(usize, raw_addr + @sizeOf(usize), align_bytes);
    const slot: *usize = @ptrFromInt(aligned_addr - @sizeOf(usize));
    slot.* = raw_addr;
    return @ptrFromInt(aligned_addr);
}

fn winHeapResize(_: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, _: usize) bool {
    if (alignment.toByteUnits() > win_heap_align) return false;
    const heap = GetProcessHeap() orelse return false;
    return HeapReAlloc(heap, HEAP_REALLOC_IN_PLACE_ONLY, memory.ptr, new_len) != null;
}

fn winHeapRemap(_: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, _: usize) ?[*]u8 {
    if (alignment.toByteUnits() > win_heap_align) return null;
    const heap = GetProcessHeap() orelse return null;
    const p = HeapReAlloc(heap, 0, memory.ptr, new_len) orelse return null;
    return @ptrCast(p);
}

fn winHeapFree(_: *anyopaque, memory: []u8, alignment: std.mem.Alignment, _: usize) void {
    const heap = GetProcessHeap() orelse return;
    if (alignment.toByteUnits() <= win_heap_align) {
        _ = HeapFree(heap, 0, memory.ptr);
        return;
    }
    const slot: *const usize = @ptrFromInt(@intFromPtr(memory.ptr) - @sizeOf(usize));
    const raw: *anyopaque = @ptrFromInt(slot.*);
    _ = HeapFree(heap, 0, raw);
}

/// Total user + kernel CPU time consumed by the current process, in nanoseconds.
pub fn processCpuTimeNs() i64 {
    const proc = GetCurrentProcess();
    var create: FILETIME = undefined;
    var exit: FILETIME = undefined;
    var kernel: FILETIME = undefined;
    var user: FILETIME = undefined;
    if (GetProcessTimes(proc, &create, &exit, &kernel, &user) == 0) return 0;
    const kt: u64 = (@as(u64, kernel.dwHighDateTime) << 32) | @as(u64, kernel.dwLowDateTime);
    const ut: u64 = (@as(u64, user.dwHighDateTime) << 32) | @as(u64, user.dwLowDateTime);
    return @intCast((kt + ut) * 100);
}

fn fileTimeTicks(ft: FILETIME) i64 {
    return @intCast((@as(u64, ft.dwHighDateTime) << 32) | @as(u64, ft.dwLowDateTime));
}

/// When the current process was created, on the `clockNow` clock, in nanoseconds.
pub fn processStartClockNs() i64 {
    var create: FILETIME = undefined;
    var exit: FILETIME = undefined;
    var kernel: FILETIME = undefined;
    var user: FILETIME = undefined;
    const now_clock = clockNow();
    if (GetProcessTimes(GetCurrentProcess(), &create, &exit, &kernel, &user) == 0) return now_clock;
    var now: FILETIME = undefined;
    GetSystemTimePreciseAsFileTime(&now);
    return now_clock - @max(fileTimeTicks(now) - fileTimeTicks(create), 0) * 100;
}

/// Private working set of the current process in bytes: the memory Task Manager shows for it.
pub fn privateWorkingSetBytes() ?u64 {
    var counters = PROCESS_MEMORY_COUNTERS_EX2{ .cb = @sizeOf(PROCESS_MEMORY_COUNTERS_EX2) };
    if (K32GetProcessMemoryInfo(GetCurrentProcess(), &counters, counters.cb) == 0) return null;
    return counters.PrivateWorkingSetSize;
}

pub fn utf16z(comptime s: []const u8) [*:0]const u16 {
    const L = std.unicode.utf8ToUtf16LeStringLiteral;
    return L(s);
}

pub fn loword(v: LPARAM) i32 {
    return @as(i32, @as(i16, @truncate(@as(isize, v))));
}
pub fn hiword(v: LPARAM) i32 {
    return @as(i32, @as(i16, @truncate(@as(isize, v) >> 16)));
}

// QPC clock, in nanoseconds.
var qpc_freq = std.atomic.Value(i64).init(0);
pub fn clockNow() i64 {
    var freq = qpc_freq.load(.monotonic);
    if (freq == 0) {
        var f: i64 = 0;
        _ = QueryPerformanceFrequency(&f);
        if (f != 0) {
            qpc_freq.store(f, .monotonic);
            freq = f;
        }
    }
    var t: i64 = 0;
    _ = QueryPerformanceCounter(&t);
    if (freq == 0) return 0;
    return @divTrunc(t, freq) * 1_000_000_000 + @divTrunc(@mod(t, freq) * 1_000_000_000, freq);
}
