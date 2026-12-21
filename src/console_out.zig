const std = @import("std");

/// Bytes of console text waiting for the writer thread. A paused console
/// (a selection, a drag of its window) holds them; text that does not fit is
/// dropped whole and only counted, so no caller ever waits for the console.
pub const capacity = 128 * 1024;
const chunk_max = 4096;
const live_max = 512;

/// Byte ring of whole UTF-8 texts. `take` never splits a code point.
pub const Ring = struct {
    buf: [capacity]u8 = undefined,
    head: usize = 0,
    len: usize = 0,
    dropped_lines: usize = 0,

    pub fn push(self: *Ring, text: []const u8) bool {
        if (text.len == 0) return true;
        if (text.len > capacity - self.len) {
            self.dropped_lines += @max(1, std.mem.count(u8, text, "\n"));
            return false;
        }
        var at = (self.head + self.len) % capacity;
        var rest = text;
        while (rest.len > 0) {
            const n = @min(rest.len, capacity - at);
            @memcpy(self.buf[at..][0..n], rest[0..n]);
            rest = rest[n..];
            at = (at + n) % capacity;
        }
        self.len += text.len;
        return true;
    }

    pub fn take(self: *Ring, out: []u8) usize {
        var n = @min(self.len, out.len);
        while (n > 0 and n < self.len and self.byte(n) & 0xC0 == 0x80) n -= 1;
        if (n == 0 and self.len > 0) n = @min(self.len, out.len);
        for (out[0..n], 0..) |*b, i| b.* = self.byte(i);
        self.head = (self.head + n) % capacity;
        self.len -= n;
        return n;
    }

    fn byte(self: *const Ring, i: usize) u8 {
        return self.buf[(self.head + i) % capacity];
    }
};

/// The dev console as seen by every thread of one binary (the exe or
/// core.dll): `write` and `live` only copy into memory and wake a writer
/// thread, which alone calls the console API. A console that stops reading
/// (Quick Edit selection, window drag, scroll-lock) stalls that thread only.
pub fn Console(comptime w: type) type {
    return struct {
        var lock: std.Thread.Mutex = .{};
        var ring: Ring = .{};
        var live_text: [live_max]u8 = undefined;
        var live_len: usize = 0;
        var live_dirty = false;
        var busy = false;
        var wake: std.Thread.ResetEvent = .{};
        var started = std.once(start);
        var running = false;

        var out: ?w.HANDLE = null;
        var shown_live: [live_max]u8 = undefined;
        var shown_live_len: usize = 0;
        var live_at: ?w.COORD = null;
        var chunk: [chunk_max]u8 = undefined;
        var wide: [chunk_max * 2 + 2]u16 = undefined;

        pub fn write(text: []const u8) void {
            if (text.len == 0) return;
            started.call();
            if (!running) return;
            lock.lock();
            _ = ring.push(text);
            lock.unlock();
            wake.set();
        }

        /// The line kept under everything written, redrawn in place
        /// (the dev console's "> ..." typing line). Empty removes it.
        pub fn live(text: []const u8) void {
            started.call();
            if (!running) return;
            lock.lock();
            const n = @min(text.len, live_max);
            @memcpy(live_text[0..n], text[0..n]);
            live_len = n;
            live_dirty = true;
            lock.unlock();
            wake.set();
        }

        /// Waits up to `timeout_ms` for the writer to empty the queue. Only
        /// for paths that end the process or wait for Enter anyway.
        pub fn flush(timeout_ms: u32) void {
            if (!running) return;
            var waited: u32 = 0;
            while (waited < timeout_ms) : (waited += 5) {
                lock.lock();
                const idle = ring.len == 0 and !live_dirty and !busy;
                lock.unlock();
                if (idle) return;
                std.Thread.sleep(5 * std.time.ns_per_ms);
            }
        }

        fn start() void {
            const t = std.Thread.spawn(.{ .stack_size = 64 * 1024 }, loop, .{}) catch return;
            t.detach();
            running = true;
        }

        fn loop() void {
            while (true) {
                wake.wait();
                wake.reset();
                drain();
            }
        }

        fn drain() void {
            var cleared = false;
            while (true) {
                lock.lock();
                const n = ring.take(&chunk);
                const dropped = if (ring.len == 0) ring.dropped_lines else 0;
                if (dropped > 0) ring.dropped_lines = 0;
                busy = n > 0 or dropped > 0 or live_dirty;
                lock.unlock();
                if (n == 0 and dropped == 0) break;
                if (!cleared) {
                    clearLive();
                    cleared = true;
                }
                show(chunk[0..n]);
                if (dropped > 0) {
                    var buf: [160]u8 = undefined;
                    show(std.fmt.bufPrint(&buf, "[consola] {d} líneas no se mostraron mientras la consola estaba en pausa; están en logs\\console.log\n", .{dropped}) catch "");
                }
            }
            lock.lock();
            const dirty = live_dirty;
            if (dirty) {
                @memcpy(shown_live[0..live_len], live_text[0..live_len]);
                shown_live_len = live_len;
                live_dirty = false;
            }
            lock.unlock();
            if (dirty or cleared) {
                if (!cleared) clearLive();
                if (shown_live_len > 0) drawLive();
            }
            lock.lock();
            busy = false;
            lock.unlock();
        }

        fn handle() ?w.HANDLE {
            if (out) |h| return h;
            const raw = w.CreateFileW(w.utf16z("CONOUT$"), w.GENERIC_READ | w.GENERIC_WRITE, w.FILE_SHARE_READ | w.FILE_SHARE_WRITE, null, w.OPEN_EXISTING, 0, null);
            if (raw == w.INVALID_HANDLE_VALUE) return null;
            out = @ptrFromInt(@as(usize, @bitCast(raw)));
            return out;
        }

        fn show(text: []const u8) void {
            const h = handle() orelse return;
            const n = std.unicode.wtf8ToWtf16Le(&wide, text) catch return;
            _ = w.WriteConsoleW(h, &wide, @intCast(n), null, null);
        }

        fn drawLive() void {
            const h = handle() orelse return;
            var info: w.CONSOLE_SCREEN_BUFFER_INFO = undefined;
            if (w.GetConsoleScreenBufferInfo(h, &info) == 0) return;
            live_at = info.dwCursorPosition;
            show("> ");
            show(shown_live[0..shown_live_len]);
        }

        fn clearLive() void {
            const at = live_at orelse return;
            live_at = null;
            const h = handle() orelse return;
            var info: w.CONSOLE_SCREEN_BUFFER_INFO = undefined;
            if (w.GetConsoleScreenBufferInfo(h, &info) == 0) return;
            const width: i32 = info.dwSize.X;
            const cur = info.dwCursorPosition;
            const cells = (@as(i32, cur.Y) - at.Y) * width + (@as(i32, cur.X) - at.X);
            if (cells > 0) {
                var filled: u32 = 0;
                _ = w.FillConsoleOutputCharacterW(h, ' ', @intCast(cells), at, &filled);
            }
            _ = w.SetConsoleCursorPosition(h, at);
        }
    };
}

test "ring keeps text in order across the wrap" {
    const ring = try std.testing.allocator.create(Ring);
    defer std.testing.allocator.destroy(ring);
    ring.* = .{};
    ring.head = capacity - 3;
    try std.testing.expect(ring.push("hola mundo"));
    var out: [32]u8 = undefined;
    const n = ring.take(&out);
    try std.testing.expectEqualStrings("hola mundo", out[0..n]);
    try std.testing.expectEqual(@as(usize, 0), ring.len);
}

test "a full ring drops whole texts and counts their lines" {
    const ring = try std.testing.allocator.create(Ring);
    defer std.testing.allocator.destroy(ring);
    ring.* = .{};
    const big = try std.testing.allocator.alloc(u8, capacity - 4);
    defer std.testing.allocator.free(big);
    @memset(big, 'a');
    try std.testing.expect(ring.push(big));
    try std.testing.expect(!ring.push("uno\ndos\n"));
    try std.testing.expect(!ring.push("tres y cuatro"));
    try std.testing.expectEqual(@as(usize, 3), ring.dropped_lines);
    try std.testing.expect(ring.push("ok\n"));
    try std.testing.expectEqual(capacity - 1, ring.len);
}

test "take never splits a code point" {
    const ring = try std.testing.allocator.create(Ring);
    defer std.testing.allocator.destroy(ring);
    ring.* = .{};
    try std.testing.expect(ring.push("aé"));
    var out: [2]u8 = undefined;
    const n = ring.take(&out);
    try std.testing.expectEqualStrings("a", out[0..n]);
    var rest: [8]u8 = undefined;
    const m = ring.take(&rest);
    try std.testing.expectEqualStrings("é", rest[0..m]);
}
