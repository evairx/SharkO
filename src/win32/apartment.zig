const std = @import("std");
const kernel32 = @import("kernel32.zig");

const Init = *const fn (?*anyopaque, u32) callconv(.winapi) i32;
const Uninit = *const fn () callconv(.winapi) void;
const FreeUnused = *const fn (u32, u32) callconv(.winapi) void;

pub const Apartment = struct {
    dll: ?*anyopaque = null,
    entered: bool = false,

    pub fn enter() Apartment {
        const name = std.unicode.utf8ToUtf16LeStringLiteral("ole32.dll");
        const dll = kernel32.LoadLibraryW(name) orelse return .{};
        const init: Init = @ptrCast(kernel32.GetProcAddress(dll, "CoInitializeEx") orelse return .{ .dll = @ptrCast(dll) });
        return .{ .dll = @ptrCast(dll), .entered = init(null, 0x2 | 0x4) >= 0 };
    }

    pub fn leave(self: Apartment) void {
        const dll = self.dll orelse return;
        if (kernel32.GetProcAddress(@ptrCast(dll), "CoFreeUnusedLibrariesEx")) |p| {
            const free_unused: FreeUnused = @ptrCast(p);
            free_unused(0, 0);
        }
        if (self.entered) {
            if (kernel32.GetProcAddress(@ptrCast(dll), "CoUninitialize")) |p| {
                const uninit: Uninit = @ptrCast(p);
                uninit();
            }
        }
    }
};
