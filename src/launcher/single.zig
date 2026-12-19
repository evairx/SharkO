const std = @import("std");
const w = @import("win32");
const opts = @import("launcher_options");
const win = @import("single_window.zig");
const legacy = @import("single_legacy.zig");

const name = instanceName(opts.app_name);
const legacy_name = instanceName(opts.legacy_name);
const has_legacy = opts.update_enabled and opts.legacy_name.len != 0;

fn instanceName(comptime app: []const u8) [:0]const u16 {
    return std.unicode.utf8ToUtf16LeStringLiteral("Local\\" ++ app ++ "-instance");
}

const error_already_exists: u32 = 183;
const page_readwrite: u32 = 0x04;
const file_map_write: u32 = 0x02;
const step_ms: u32 = 50;
const owner_wait_ms: u32 = 3000;
const window_wait_ms: u32 = 5000;
const parent_wait_ms: u32 = 30_000;
const max_tries: u32 = 40;

var mapping: ?w.HANDLE = null;
var legacy_mapping: ?w.HANDLE = null;

const Claim = union(enum) {
    mine,
    taken: u32,
};

pub fn claimOrFocus(after: u32) void {
    if (after != 0) waitExit(after, parent_wait_ms);
    focusIfTaken(claim(name, &mapping));
    if (!has_legacy) return;
    focusIfTaken(claim(legacy_name, &legacy_mapping));
    if (legacy.find(opts.legacy_name)) |h| raiseAndExit(h);
}

fn focusIfTaken(c: Claim) void {
    switch (c) {
        .mine => {},
        .taken => |owner| {
            focus(owner);
            w.ExitProcess(0);
        },
    }
}

fn raiseAndExit(h: w.HWND) noreturn {
    win.raise(h);
    w.ExitProcess(0);
}

fn claim(object: [:0]const u16, keep: *?w.HANDLE) Claim {
    var tries: u32 = 0;
    while (tries < max_tries) : (tries += 1) {
        const anon: w.HANDLE = @ptrFromInt(@as(usize, @bitCast(w.INVALID_HANDLE_VALUE)));
        const h = w.CreateFileMappingW(anon, null, page_readwrite, 0, @sizeOf(u32), object) orelse return .mine;
        const existed = w.GetLastError() == error_already_exists;
        const view = w.MapViewOfFile(h, file_map_write, 0, 0, @sizeOf(u32)) orelse {
            if (existed) {
                _ = w.CloseHandle(h);
                w.Sleep(step_ms);
                continue;
            }
            keep.* = h;
            return .mine;
        };
        const slot: *u32 = @ptrCast(@alignCast(view));
        if (!existed) {
            @atomicStore(u32, slot, w.GetCurrentProcessId(), .release);
            keep.* = h;
            return .mine;
        }
        const owner = readOwner(slot);
        _ = w.UnmapViewOfFile(view);
        _ = w.CloseHandle(h);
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
    var pid = owner;
    var waited: u32 = 0;
    while (waited < window_wait_ms) : (waited += step_ms) {
        if (win.first(u32, &pid, ownedBy)) |h| {
            win.raise(h);
            return;
        }
        if (!alive(owner)) return;
        w.Sleep(step_ms);
    }
}

fn ownedBy(pid: *u32, h: w.HWND) bool {
    return win.pidOf(h) == pid.*;
}
