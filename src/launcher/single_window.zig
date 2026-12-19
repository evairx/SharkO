const std = @import("std");
const w = @import("win32");

const classes = [_][]const u16{
    std.unicode.utf8ToUtf16LeStringLiteral("appLauncherWindow"),
    std.unicode.utf8ToUtf16LeStringLiteral("golayoutZigWindow"),
};

const gw_owner: u32 = 4;
const sw_restore: i32 = 9;

pub fn isAppWindow(h: w.HWND) bool {
    if (w.IsWindowVisible(h) == 0 or w.GetWindow(h, gw_owner) != null) return false;
    var buf: [64]u16 = undefined;
    const n = w.GetClassNameW(h, &buf, buf.len);
    if (n <= 0) return false;
    for (classes) |c| {
        if (std.mem.eql(u16, buf[0..@intCast(n)], c)) return true;
    }
    return false;
}

pub fn pidOf(h: w.HWND) u32 {
    var pid: u32 = 0;
    _ = w.GetWindowThreadProcessId(h, &pid);
    return pid;
}

pub fn raise(main: w.HWND) void {
    _ = w.AllowSetForegroundWindow(pidOf(main));
    if (w.IsIconic(main) != 0) _ = w.ShowWindow(main, sw_restore);
    const target = w.GetLastActivePopup(main) orelse main;
    _ = w.SetForegroundWindow(target);
}

pub fn first(comptime Ctx: type, ctx: *Ctx, comptime accept: fn (*Ctx, w.HWND) bool) ?w.HWND {
    const Search = struct {
        ctx: *Ctx,
        found: ?w.HWND = null,

        fn visit(h: w.HWND, lp: w.LPARAM) callconv(.winapi) i32 {
            const s: *@This() = @ptrFromInt(@as(usize, @bitCast(lp)));
            if (!isAppWindow(h) or !accept(s.ctx, h)) return 1;
            s.found = h;
            return 0;
        }
    };
    var s: Search = .{ .ctx = ctx };
    _ = w.EnumWindows(Search.visit, @bitCast(@intFromPtr(&s)));
    return s.found;
}
