const types = @import("types.zig");
const HWND = types.HWND;
const HDC = types.HDC;
const HBITMAP = types.HBITMAP;
const HGDIOBJ = types.HGDIOBJ;
const HANDLE = types.HANDLE;
const OPENFILENAMEW = types.OPENFILENAMEW;
const BITMAPINFO = types.BITMAPINFO;

pub extern "gdi32" fn CreateCompatibleDC(?HDC) callconv(.winapi) ?HDC;
pub extern "gdi32" fn CreateBitmap(i32, i32, u32, u32, ?*const anyopaque) callconv(.winapi) ?HBITMAP;
pub extern "gdi32" fn CreateDIBSection(?HDC, *const BITMAPINFO, u32, *?*anyopaque, ?HANDLE, u32) callconv(.winapi) ?HBITMAP;
pub extern "gdi32" fn SelectObject(HDC, ?HGDIOBJ) callconv(.winapi) ?HGDIOBJ;
pub extern "gdi32" fn DeleteObject(?HGDIOBJ) callconv(.winapi) i32;
pub extern "gdi32" fn DeleteDC(HDC) callconv(.winapi) i32;
pub extern "gdi32" fn BitBlt(HDC, i32, i32, i32, i32, ?HDC, i32, i32, u32) callconv(.winapi) i32;
pub extern "gdi32" fn GetStockObject(i32) callconv(.winapi) ?HGDIOBJ;
pub extern "dwmapi" fn DwmFlush() callconv(.winapi) i32;
pub extern "dwmapi" fn DwmSetWindowAttribute(HWND, u32, *const anyopaque, u32) callconv(.winapi) i32;

const dwmwa_cloak: u32 = 13;

pub fn cloakWindow(h: HWND, hidden: bool) void {
    const v: u32 = if (hidden) 1 else 0;
    _ = DwmSetWindowAttribute(h, dwmwa_cloak, &v, @sizeOf(u32));
}
pub extern "advapi32" fn RegGetValueW(usize, [*:0]const u16, [*:0]const u16, u32, ?*anyopaque, ?*anyopaque, ?*u32) callconv(.winapi) i32;
pub extern "comdlg32" fn GetOpenFileNameW(*OPENFILENAMEW) callconv(.winapi) i32;
pub extern "comdlg32" fn GetSaveFileNameW(*OPENFILENAMEW) callconv(.winapi) i32;
