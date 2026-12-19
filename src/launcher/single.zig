const std = @import("std");
const w = @import("win32");
const opts = @import("launcher_options");

const name = std.unicode.utf8ToUtf16LeStringLiteral("Local\\" ++ opts.app_name ++ "-instance");
const classes = [_][]const u16{
    std.unicode.utf8ToUtf16LeStringLiteral("appLauncherWindow"),
    std.unicode.utf8ToUtf16LeStringLiteral("golayoutZigWindow"),
};

const error_already_exists: u32 = 183;
const page_readwrite: u32 = 0x04;
const file_map_write: u32 = 0x02;
const gw_owner: u32 = 4;
const sw_restore: i32 = 9;
const step_ms: u32 = 50;
const owner_wait_ms: u32 = 3000;
const window_wait_ms: u32 = 5000;
const parent_wait_ms: u32 = 30_000;
const max_tries: u32 = 40;

var mapping: ?w.HANDLE = null;

const Claim = union(enum) {
    mine,
    taken: u32,
};

pub fn claimOrFocus(after: u32) void {
    switch (claim(after)) {
        .mine => {},
        .taken => |owner| {
            focus(owner);
            w.ExitProcess(0);
        },
    }
}

fn claim(after: u32) Claim {
    var waited_parent = false;
    var tries: u32 = 0;
    while (tries < max_tries) : (tries += 1) {
        const anon: w.HANDLE = @ptrFromInt(@as(usize, @bitCast(w.INVALID_HANDLE_VALUE)));
        const h = w.CreateFileMappingW(anon, null, page_readwrite, 0, @sizeOf(u32), name) orelse return .mine;
        const existed = w.GetLastError() == error_already_exists;
        const view = w.MapViewOfFile(h, file_map_write, 0, 0, @sizeOf(u32)) orelse {
            if (existed) {
                _ = w.CloseHandle(h);
                w.Sleep(step_ms);
                continue;
            }
            mapping = h;
            return .mine;
        };
        const slot: *u32 = @ptrCast(@alignCast(view));
        if (!existed) {
            @atomicStore(u32, slot, w.GetCurrentProcessId(), .release);
            mapping = h;
            return .mine;
        }
        const owner = readOwner(slot);
        _ = w.UnmapViewOfFile(view);
        _ = w.CloseHandle(h);
        if (owner != 0 and owner == after and !waited_parent) {
            waited_parent = true;
            waitExit(owner, parent_wait_ms);
            continue;
        }
        if (owner != 0 and alive(owner)) return .{ .taken = owner };
        w.Sleep(step_ms);
    }
    return .{ .taken = 0 };
}

fn readOwner(slot: *u32) u32 {
    var waited: u32 = 0;
    while (true) : (waited += step_ms) {
        const pid = @atomicLoad(u32, slot, .acquire);
        if (pid != 0 or waited >= owner_wait_ms) return pid;
        w.Sleep(step_ms);
    }
}

fn alive(pid: u32) bool {
    const h = w.OpenProcess(w.SYNCHRONIZE, 0, pid) orelse return false;
    defer _ = w.CloseHandle(h);
    return w.WaitForSingleObject(h, 0) != 0;
}

fn waitExit(pid: u32, ms: u32) void {
    const h = w.OpenProcess(w.SYNCHRONIZE, 0, pid) orelse return;
    _ = w.WaitForSingleObject(h, ms);
    _ = w.CloseHandle(h);
}

fn focus(owner: u32) void {
    if (owner == 0) return;
    _ = w.AllowSetForegroundWindow(owner);
    var waited: u32 = 0;
    while (waited < window_wait_ms) : (waited += step_ms) {
        if (find(owner)) |main| {
            raise(main);
            return;
        }
        if (!alive(owner)) return;
        w.Sleep(step_ms);
    }
}

fn raise(main: w.HWND) void {
    if (w.IsIconic(main) != 0) _ = w.ShowWindow(main, sw_restore);
    const target = w.GetLastActivePopup(main) orelse main;
    _ = w.SetForegroundWindow(target);
}

const Search = struct {
    pid: u32,
    found: ?w.HWND = null,
};

fn find(pid: u32) ?w.HWND {
    var s: Search = .{ .pid = pid };
    _ = w.EnumWindows(visit, @bitCast(@intFromPtr(&s)));
    return s.found;
}

fn visit(h: w.HWND, lp: w.LPARAM) callconv(.winapi) i32 {
    const s: *Search = @ptrFromInt(@as(usize, @bitCast(lp)));
    var pid: u32 = 0;
    _ = w.GetWindowThreadProcessId(h, &pid);
    if (pid != s.pid or w.IsWindowVisible(h) == 0 or w.GetWindow(h, gw_owner) != null) return 1;
    var buf: [64]u16 = undefined;
    const n = w.GetClassNameW(h, &buf, buf.len);
    if (n <= 0) return 1;
    if (!isAppClass(buf[0..@intCast(n)])) return 1;
    s.found = h;
    return 0;
}

fn isAppClass(class: []const u16) bool {
    for (classes) |c| {
        if (std.mem.eql(u16, class, c)) return true;
    }
    return false;
}
