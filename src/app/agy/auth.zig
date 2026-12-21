const std = @import("std");
const proc = @import("../cmdc/proc.zig");
const conn_mod = @import("conn.zig");
const rpc = @import("rpc.zig");
const wire = @import("../codex/wire.zig");

/// What a sign-in check found. `unopened`: the CLI did not start; `unknown`:
/// it answered something else, so the chat goes on and shows its own error.
pub const Check = enum(u8) { none, ready, signed_out, unopened, unknown };

pub const CheckJob = struct {
    a: std.mem.Allocator,
    guard: *proc.Guard,
    result: *std.atomic.Value(Check),
    busy: *std.atomic.Value(bool),
    exe: []u8,
    dir: []u8,
    version: []const u8,

    pub fn deinit(self: *CheckJob) void {
        self.a.free(self.exe);
        self.a.free(self.dir);
    }
};

/// Asks the official CLI, over ACP, whether it has a sign-in: a session/new
/// in a process of its own, ended right after. SharkO never signs in for the
/// user nor reads the CLI's credentials: the user does it with `agy` in the
/// terminal (developer, 2026-12-21).
pub fn runCheck(job: CheckJob) void {
    var owned = job;
    const result = check(&owned);
    owned.result.store(result, .release);
    owned.busy.store(false, .release);
    owned.deinit();
}

fn check(job: *CheckJob) Check {
    var conn = conn_mod.Conn.init(job.a, false);
    defer conn.deinit();
    defer job.guard.release();
    if (job.guard.isCanceled()) return .none;
    conn.guard = job.guard;
    conn.ensure(job.exe, job.dir, job.version) catch return if (job.guard.isCanceled()) .unknown else .unopened;
    const params = sessionParams(job.a, job.dir) catch return .unknown;
    defer job.a.free(params);
    const line = conn.request("session/new", params) catch return .unknown;
    defer job.a.free(line);
    return checkOf(job.a, line);
}

fn sessionParams(a: std.mem.Allocator, dir: []const u8) ![]u8 {
    var out: std.ArrayListUnmanaged(u8) = .{};
    errdefer out.deinit(a);
    try out.appendSlice(a, "{\"cwd\":");
    try wire.writeJsonString(&out, a, dir);
    try out.appendSlice(a, ",\"mcpServers\":[]}");
    return out.toOwnedSlice(a);
}

fn checkOf(a: std.mem.Allocator, line: []const u8) Check {
    const parsed = std.json.parseFromSlice(std.json.Value, a, line, .{}) catch return .unknown;
    defer parsed.deinit();
    const root = rpc.objectOf(parsed.value) orelse return .unknown;
    if (rpc.failureOf(root)) |failure| return if (rpc.isAuthFailure(failure)) .signed_out else .unknown;
    return if (rpc.childObject(root, "result") != null) .ready else .unknown;
}

test "the CLI's answer to session/new tells whether it has a sign-in" {
    const a = std.testing.allocator;
    try std.testing.expectEqual(Check.signed_out, checkOf(a, "{\"jsonrpc\":\"2.0\",\"error\":{\"code\":-32000,\"message\":\"Authentication required\"},\"id\":2}"));
    try std.testing.expectEqual(Check.ready, checkOf(a, "{\"jsonrpc\":\"2.0\",\"result\":{\"sessionId\":\"s-1\"},\"id\":2}"));
    try std.testing.expectEqual(Check.unknown, checkOf(a, "{\"jsonrpc\":\"2.0\",\"error\":{\"code\":-32603,\"message\":\"Internal error\"},\"id\":2}"));
    try std.testing.expectEqual(Check.unknown, checkOf(a, "no json"));
}
