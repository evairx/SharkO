const std = @import("std");
const flate = std.compress.flate;

pub const Error = error{ OutOfMemory, TooLarge };

pub const Civil = struct { year: u16, month: u8, day: u8, hour: u8, minute: u8, second: u8 };

pub fn civil(unix_s: i64) Civil {
    const secs: u64 = @intCast(@max(unix_s, 315532800));
    const es = std.time.epoch.EpochSeconds{ .secs = secs };
    const yd = es.getEpochDay().calculateYearDay();
    const md = yd.calculateMonthDay();
    const ds = es.getDaySeconds();
    return .{
        .year = @min(yd.year, 2107),
        .month = md.month.numeric(),
        .day = md.day_index + 1,
        .hour = ds.getHoursIntoDay(),
        .minute = ds.getMinutesIntoHour(),
        .second = ds.getSecondsIntoMinute(),
    };
}

const limit: usize = 0xFFFF0000;

pub const Writer = struct {
    a: std.mem.Allocator,
    out: std.ArrayListUnmanaged(u8) = .{},
    central: std.ArrayListUnmanaged(u8) = .{},
    scratch: std.ArrayListUnmanaged(u8) = .{},
    count: u32 = 0,
    dos_time: u16,
    dos_date: u16,

    pub fn init(a: std.mem.Allocator, unix_s: i64) Writer {
        const c = civil(unix_s);
        const date: u32 = (@as(u32, c.year - 1980) << 9) | (@as(u32, c.month) << 5) | c.day;
        const time: u32 = (@as(u32, c.hour) << 11) | (@as(u32, c.minute) << 5) | (c.second / 2);
        return .{ .a = a, .dos_time = @intCast(time), .dos_date = @intCast(date) };
    }

    pub fn deinit(self: *Writer) void {
        self.out.deinit(self.a);
        self.central.deinit(self.a);
        self.scratch.deinit(self.a);
    }

    fn put16(list: *std.ArrayListUnmanaged(u8), a: std.mem.Allocator, v: u16) !void {
        var buf: [2]u8 = undefined;
        std.mem.writeInt(u16, &buf, v, .little);
        try list.appendSlice(a, &buf);
    }

    fn put32(list: *std.ArrayListUnmanaged(u8), a: std.mem.Allocator, v: u32) !void {
        var buf: [4]u8 = undefined;
        std.mem.writeInt(u32, &buf, v, .little);
        try list.appendSlice(a, &buf);
    }

    pub fn add(self: *Writer, name: []const u8, data: []const u8, try_deflate: bool) Error!void {
        if (self.count >= 65535 or name.len > 65535 or data.len >= limit) return error.TooLarge;
        const crc = std.hash.Crc32.hash(data);
        var method: u16 = 0;
        var payload = data;
        if (try_deflate and data.len > 32) {
            self.scratch.clearRetainingCapacity();
            var fbs = std.io.fixedBufferStream(data);
            flate.compress(fbs.reader(), self.scratch.writer(self.a), .{}) catch return error.OutOfMemory;
            if (self.scratch.items.len + 4 < data.len) {
                method = 8;
                payload = self.scratch.items;
            }
        }
        const offset = self.out.items.len;
        const total = offset + 30 + name.len + payload.len + self.central.items.len + 46 + name.len + 22;
        if (total >= limit) return error.TooLarge;
        const o = &self.out;
        const a = self.a;
        try put32(o, a, 0x04034b50);
        try put16(o, a, 20);
        try put16(o, a, 0x0800);
        try put16(o, a, method);
        try put16(o, a, self.dos_time);
        try put16(o, a, self.dos_date);
        try put32(o, a, crc);
        try put32(o, a, @intCast(payload.len));
        try put32(o, a, @intCast(data.len));
        try put16(o, a, @intCast(name.len));
        try put16(o, a, 0);
        try o.appendSlice(a, name);
        try o.appendSlice(a, payload);
        const c = &self.central;
        try put32(c, a, 0x02014b50);
        try put16(c, a, 20);
        try put16(c, a, 20);
        try put16(c, a, 0x0800);
        try put16(c, a, method);
        try put16(c, a, self.dos_time);
        try put16(c, a, self.dos_date);
        try put32(c, a, crc);
        try put32(c, a, @intCast(payload.len));
        try put32(c, a, @intCast(data.len));
        try put16(c, a, @intCast(name.len));
        try put16(c, a, 0);
        try put16(c, a, 0);
        try put16(c, a, 0);
        try put16(c, a, 0);
        try put32(c, a, 0);
        try put32(c, a, @intCast(offset));
        try c.appendSlice(a, name);
        self.count += 1;
    }

    pub fn finish(self: *Writer) Error![]u8 {
        const a = self.a;
        const dir_offset = self.out.items.len;
        const dir_size = self.central.items.len;
        if (dir_offset + dir_size + 22 >= limit) return error.TooLarge;
        try self.out.appendSlice(a, self.central.items);
        const o = &self.out;
        try put32(o, a, 0x06054b50);
        try put16(o, a, 0);
        try put16(o, a, 0);
        try put16(o, a, @intCast(self.count));
        try put16(o, a, @intCast(self.count));
        try put32(o, a, @intCast(dir_size));
        try put32(o, a, @intCast(dir_offset));
        try put16(o, a, 0);
        self.central.clearAndFree(a);
        self.scratch.clearAndFree(a);
        return self.out.toOwnedSlice(a);
    }
};
