const std = @import("std");
const constants = @import("constants.zig");
const kernel32 = @import("kernel32.zig");
const HEAP_REALLOC_IN_PLACE_ONLY = constants.HEAP_REALLOC_IN_PLACE_ONLY;
const GetProcessHeap = kernel32.GetProcessHeap;
const HeapAlloc = kernel32.HeapAlloc;
const HeapReAlloc = kernel32.HeapReAlloc;
const HeapFree = kernel32.HeapFree;

pub fn trimHeaps() void {
    const info = [2]u32{ 1, 0 };
    _ = kernel32.HeapSetInformation(null, 3, &info, @sizeOf(@TypeOf(info)));
}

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
