const std = @import("std");
const net = @import("net.zig");
const rpc = @import("rpc.zig");
const calls = @import("calls.zig");

pub const mcp_path = "/mcp";
pub const max_head = 16 * 1024;
pub const max_body = 8 * 1024 * 1024;
const idle_ticks = 480;
const chunk_len = 4096;

pub const Site = struct {
    api: net.Api,
    port: u16,
    token: []const u8,
    tools: []const u8,
    gate: *calls.Gate,
    stop: *const std.atomic.Value(bool),
};

pub const Head = struct {
    method: []const u8 = "",
    path: []const u8 = "",
    host: ?[]const u8 = null,
    origin: bool = false,
    authorization: ?[]const u8 = null,
    content_length: ?usize = null,
    transfer_encoding: bool = false,
    close: bool = false,
};

pub const Parsed = struct {
    head: Head,
    body: []const u8,
    consumed: usize,
};

pub const Failure = error{ Malformed, Forbidden, Chunked, LengthRequired, TooLarge, HeadTooLarge };

pub fn parseHead(block: []const u8) error{Malformed}!Head {
    var lines = std.mem.splitScalar(u8, block, '\n');
    const request_line = std.mem.trimRight(u8, lines.next() orelse return error.Malformed, "\r");
    var words = std.mem.splitScalar(u8, request_line, ' ');
    var head = Head{};
    head.method = words.next() orelse return error.Malformed;
    const target = words.next() orelse return error.Malformed;
    const version = words.next() orelse return error.Malformed;
    if (words.next() != null or !std.mem.startsWith(u8, version, "HTTP/1.")) return error.Malformed;
    head.path = target[0 .. std.mem.indexOfScalar(u8, target, '?') orelse target.len];
    while (lines.next()) |raw| {
        const line = std.mem.trimRight(u8, raw, "\r");
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse return error.Malformed;
        const name = line[0..colon];
        const value = std.mem.trim(u8, line[colon + 1 ..], " \t");
        if (std.ascii.eqlIgnoreCase(name, "host")) {
            head.host = value;
        } else if (std.ascii.eqlIgnoreCase(name, "origin")) {
            head.origin = true;
        } else if (std.ascii.eqlIgnoreCase(name, "authorization")) {
            head.authorization = value;
        } else if (std.ascii.eqlIgnoreCase(name, "content-length")) {
            head.content_length = std.fmt.parseInt(usize, value, 10) catch return error.Malformed;
        } else if (std.ascii.eqlIgnoreCase(name, "transfer-encoding")) {
            head.transfer_encoding = true;
        } else if (std.ascii.eqlIgnoreCase(name, "connection")) {
            head.close = std.ascii.eqlIgnoreCase(value, "close");
        }
    }
    return head;
}

pub fn allowed(head: Head, port: u16, token: []const u8) bool {
    if (head.origin) return false;
    if (!hostAllowed(head.host, port)) return false;
    const auth = head.authorization orelse return false;
    if (!std.mem.startsWith(u8, auth, "Bearer ")) return false;
    return sameSecret(std.mem.trim(u8, auth["Bearer ".len..], " \t"), token);
}

fn hostAllowed(host: ?[]const u8, port: u16) bool {
    const value = host orelse return false;
    var ip_buf: [32]u8 = undefined;
    var name_buf: [32]u8 = undefined;
    const ip = std.fmt.bufPrint(&ip_buf, "127.0.0.1:{d}", .{port}) catch return false;
    const local = std.fmt.bufPrint(&name_buf, "localhost:{d}", .{port}) catch return false;
    return std.ascii.eqlIgnoreCase(value, ip) or std.ascii.eqlIgnoreCase(value, local);
}

fn sameSecret(given: []const u8, expected: []const u8) bool {
    if (given.len != expected.len or expected.len == 0) return false;
    var diff: u8 = 0;
    for (given, expected) |g, e| diff |= g ^ e;
    return diff == 0;
}

pub fn parseRequest(bytes: []const u8, port: u16, token: []const u8) Failure!?Parsed {
    const end = std.mem.indexOf(u8, bytes, "\r\n\r\n") orelse {
        if (bytes.len > max_head) return error.HeadTooLarge;
        return null;
    };
    const head = parseHead(bytes[0..end]) catch return error.Malformed;
    if (!allowed(head, port, token)) return error.Forbidden;
    if (head.transfer_encoding) return error.Chunked;
    const len = head.content_length orelse blk: {
        if (std.mem.eql(u8, head.method, "POST")) return error.LengthRequired;
        break :blk 0;
    };
    if (len > max_body) return error.TooLarge;
    const total = end + 4 + len;
    if (bytes.len < total) return null;
    return Parsed{ .head = head, .body = bytes[end + 4 .. total], .consumed = total };
}

pub fn serve(a: std.mem.Allocator, site: *const Site, sock: net.Socket) void {
    var buf = std.ArrayListUnmanaged(u8){};
    defer buf.deinit(a);
    while (true) {
        const got = parseRequest(buf.items, site.port, site.token) catch |err| {
            rejectHead(site.api, sock, err);
            return;
        };
        const parsed = got orelse {
            if (!fill(a, site, sock, &buf)) return;
            continue;
        };
        const keep = answer(a, site, sock, parsed);
        consume(&buf, parsed.consumed);
        if (!keep) return;
    }
}

fn fill(a: std.mem.Allocator, site: *const Site, sock: net.Socket, buf: *std.ArrayListUnmanaged(u8)) bool {
    var chunk: [chunk_len]u8 = undefined;
    var idle: u32 = 0;
    while (!site.stop.load(.acquire)) {
        const got = site.api.recv(sock, chunk[0..].ptr, @intCast(chunk.len), 0);
        if (got > 0) {
            buf.appendSlice(a, chunk[0..@intCast(got)]) catch return false;
            return true;
        }
        if (got == 0 or site.api.last_error() != net.wsaetimedout) return false;
        idle += 1;
        if (idle >= idle_ticks) return false;
    }
    return false;
}

fn answer(a: std.mem.Allocator, site: *const Site, sock: net.Socket, req: Parsed) bool {
    const head = req.head;
    const api = site.api;
    if (!std.mem.eql(u8, head.path, mcp_path)) return respond(api, sock, "404 Not Found", "", "", head.close);
    if (std.mem.eql(u8, head.method, "POST")) {
        const reply = rpc.handle(a, .{ .tools = site.tools, .gate = site.gate }, req.body) catch {
            return respond(api, sock, "500 Internal Server Error", "", "", true);
        };
        const json = reply orelse return respond(api, sock, "202 Accepted", "", "", head.close);
        defer a.free(json);
        return respond(api, sock, "200 OK", "", json, head.close);
    }
    if (std.mem.eql(u8, head.method, "GET")) return respond(api, sock, "405 Method Not Allowed", "Allow: POST\r\n", "", head.close);
    if (std.mem.eql(u8, head.method, "DELETE")) return respond(api, sock, "200 OK", "", "", head.close);
    return respond(api, sock, "404 Not Found", "", "", head.close);
}

fn respond(api: net.Api, sock: net.Socket, status: []const u8, extra: []const u8, body: []const u8, close: bool) bool {
    var head_buf: [256]u8 = undefined;
    const connection: []const u8 = if (close) "close" else "keep-alive";
    const head = std.fmt.bufPrint(&head_buf, "HTTP/1.1 {s}\r\n{s}Content-Type: application/json\r\nContent-Length: {d}\r\nConnection: {s}\r\n\r\n", .{ status, extra, body.len, connection }) catch return false;
    if (!net.sendAll(api, sock, head)) return false;
    if (!net.sendAll(api, sock, body)) return false;
    return !close;
}

fn rejectHead(api: net.Api, sock: net.Socket, err: Failure) void {
    const status: []const u8 = switch (err) {
        error.Malformed, error.Chunked => "400 Bad Request",
        error.Forbidden => "403 Forbidden",
        error.LengthRequired => "411 Length Required",
        error.TooLarge => "413 Payload Too Large",
        error.HeadTooLarge => "431 Request Header Fields Too Large",
    };
    _ = respond(api, sock, status, "", "", true);
}

fn consume(buf: *std.ArrayListUnmanaged(u8), n: usize) void {
    const rest = buf.items.len - n;
    std.mem.copyForwards(u8, buf.items[0..rest], buf.items[n..]);
    buf.shrinkRetainingCapacity(rest);
}

test "the request line and the headers are read whatever the case of their names" {
    const head = try parseHead("POST /mcp?x=1 HTTP/1.1\r\nhost: 127.0.0.1:4000\r\ncontent-LENGTH: 12\r\nAUTHORIZATION: Bearer abc\r\nConnection: close");
    try std.testing.expectEqualStrings("POST", head.method);
    try std.testing.expectEqualStrings("/mcp", head.path);
    try std.testing.expectEqual(@as(?usize, 12), head.content_length);
    try std.testing.expectEqualStrings("Bearer abc", head.authorization.?);
    try std.testing.expectEqualStrings("127.0.0.1:4000", head.host.?);
    try std.testing.expect(head.close);
}

test "a complete request gives its Content-Length body and the bytes it used" {
    const token = "a" ** 64;
    const bytes = "POST /mcp HTTP/1.1\r\nHost: localhost:4000\r\nAuthorization: Bearer " ++ token ++ "\r\nContent-Length: 2\r\n\r\n{}NEXT";
    const parsed = (try parseRequest(bytes, 4000, token)).?;
    try std.testing.expectEqualStrings("{}", parsed.body);
    try std.testing.expectEqual(bytes.len - 4, parsed.consumed);
    try std.testing.expect((try parseRequest(bytes[0 .. bytes.len - 6], 4000, token)) == null);
}

test "requests without the local host, without an Origin, and with the right bearer token only" {
    const token = "a" ** 64;
    const wrong = "b" ** 64;
    try std.testing.expectError(error.Forbidden, parseRequest("GET /mcp HTTP/1.1\r\nHost: localhost:4000\r\n\r\n", 4000, token));
    try std.testing.expectError(error.Forbidden, parseRequest("GET /mcp HTTP/1.1\r\nHost: localhost:4000\r\nAuthorization: Bearer " ++ wrong ++ "\r\n\r\n", 4000, token));
    try std.testing.expectError(error.Forbidden, parseRequest("GET /mcp HTTP/1.1\r\nHost: localhost:4000\r\nOrigin: http://evil.test\r\nAuthorization: Bearer " ++ token ++ "\r\n\r\n", 4000, token));
    try std.testing.expectError(error.Forbidden, parseRequest("GET /mcp HTTP/1.1\r\nHost: example.com:4000\r\nAuthorization: Bearer " ++ token ++ "\r\n\r\n", 4000, token));
    try std.testing.expect((try parseRequest("GET /mcp HTTP/1.1\r\nHost: 127.0.0.1:4000\r\nAuthorization: Bearer " ++ token ++ "\r\n\r\n", 4000, token)) != null);
}

test "chunked bodies and POST without a length are refused" {
    const token = "a" ** 64;
    try std.testing.expectError(error.Chunked, parseRequest("POST /mcp HTTP/1.1\r\nHost: localhost:4000\r\nAuthorization: Bearer " ++ token ++ "\r\nTransfer-Encoding: chunked\r\n\r\n", 4000, token));
    try std.testing.expectError(error.LengthRequired, parseRequest("POST /mcp HTTP/1.1\r\nHost: localhost:4000\r\nAuthorization: Bearer " ++ token ++ "\r\n\r\n", 4000, token));
}
