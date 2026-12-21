const std = @import("std");

const Counter = std.atomic.Value(u64);

/// The CLI connects its MCP servers in the background, so a prompt sent as
/// soon as the session opens can reach the model before it has any slide
/// tool. This follows one `agy acp` process: `mark` is SharkO's count of
/// tools/list calls before it started, so a higher count means it has them.
pub const ToolsWait = struct {
    mark: u64 = 0,
    waited: bool = false,

    pub const limit_ns: u64 = 10 * std.time.ns_per_s;
    /// From the CLI reading the list to its model getting the tools.
    pub const settle_ns: u64 = 300 * std.time.ns_per_ms;
    const step_ns: u64 = 20 * std.time.ns_per_ms;

    pub const Outcome = enum { ready, late, stopped };

    pub fn started(self: *ToolsWait, count: u64) void {
        self.* = .{ .mark = count };
    }

    pub fn connected(self: *const ToolsWait, listed: *const Counter) bool {
        return listed.load(.acquire) != self.mark;
    }

    /// Waits once per process, at most `limit`: a CLI that only connects
    /// when the prompt arrives must not hold back every message.
    pub fn wait(self: *ToolsWait, listed: *const Counter, limit: u64, settle: u64, ctx: anytype) Outcome {
        if (self.waited) return if (self.connected(listed)) .ready else .late;
        var spent: u64 = 0;
        while (!self.connected(listed)) : (spent += step_ns) {
            if (ctx.stopped()) return .stopped;
            if (spent >= limit) {
                self.waited = true;
                return .late;
            }
            std.time.sleep(step_ns);
        }
        self.waited = true;
        std.time.sleep(settle);
        return .ready;
    }
};

const Stop = struct {
    flag: bool = false,
    fn stopped(self: Stop) bool {
        return self.flag;
    }
};

test "a process that listed the tools is ready, and only its own listing counts" {
    var listed = Counter.init(4);
    var w = ToolsWait{};
    w.started(4);
    try std.testing.expect(!w.connected(&listed));
    listed.store(5, .release);
    try std.testing.expectEqual(ToolsWait.Outcome.ready, w.wait(&listed, 0, 0, Stop{}));
    w.started(5);
    try std.testing.expect(!w.connected(&listed));
}

test "the wait gives up at its limit and does not wait again" {
    var listed = Counter.init(0);
    var w = ToolsWait{};
    try std.testing.expectEqual(ToolsWait.Outcome.late, w.wait(&listed, 1, 0, Stop{}));
    try std.testing.expectEqual(ToolsWait.Outcome.late, w.wait(&listed, std.math.maxInt(u64), 0, Stop{}));
    listed.store(1, .release);
    try std.testing.expectEqual(ToolsWait.Outcome.ready, w.wait(&listed, 0, 0, Stop{}));
}

test "a stopped turn leaves the wait at once" {
    var listed = Counter.init(0);
    var w = ToolsWait{};
    try std.testing.expectEqual(ToolsWait.Outcome.stopped, w.wait(&listed, std.math.maxInt(u64), 0, Stop{ .flag = true }));
}
