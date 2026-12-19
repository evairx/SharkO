const std = @import("std");
const http = @import("http.zig");

pub const issuer_host = "auth.openai.com";
pub const client_id = "app_EMoamEEZ73f0CkXaXp7hrann";
pub const callback_port: u16 = 1455;
pub const callback_path = "/auth/callback";
pub const redirect_uri = "http://localhost:1455/auth/callback";
pub const originator = "codex_cli_rs";
pub const scope = "openid profile email offline_access api.connectors.read api.connectors.invoke";
const token_path = "/oauth/token";
const form_headers = "Content-Type: application/x-www-form-urlencoded\r\nAccept: application/json";
const b64 = std.base64.url_safe_no_pad;

pub const Pkce = struct {
    verifier: [43]u8,
    challenge: [43]u8,
    state: [43]u8,

    pub fn generate() Pkce {
        var seed: [32]u8 = undefined;
        var pkce: Pkce = undefined;
        std.crypto.random.bytes(&seed);
        _ = b64.Encoder.encode(&pkce.verifier, &seed);
        challengeFor(&pkce.verifier, &pkce.challenge);
        std.crypto.random.bytes(&seed);
        _ = b64.Encoder.encode(&pkce.state, &seed);
        return pkce;
    }
};

pub fn challengeFor(verifier: []const u8, out: *[43]u8) void {
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(verifier, &digest, .{});
    _ = b64.Encoder.encode(out, &digest);
}

pub fn appendEncoded(out: *std.ArrayListUnmanaged(u8), a: std.mem.Allocator, s: []const u8) !void {
    const hex = "0123456789ABCDEF";
    for (s) |c| {
        if (std.ascii.isAlphanumeric(c) or c == '-' or c == '.' or c == '_' or c == '~') {
            try out.append(a, c);
        } else {
            try out.append(a, '%');
            try out.append(a, hex[c >> 4]);
            try out.append(a, hex[c & 0xF]);
        }
    }
}

pub fn appendPairs(out: *std.ArrayListUnmanaged(u8), a: std.mem.Allocator, pairs: []const [2][]const u8) !void {
    for (pairs, 0..) |pair, i| {
        if (i > 0) try out.append(a, '&');
        try appendEncoded(out, a, pair[0]);
        try out.append(a, '=');
        try appendEncoded(out, a, pair[1]);
    }
}

pub fn authorizeUrl(a: std.mem.Allocator, pkce: *const Pkce) ![]u8 {
    var out = std.ArrayListUnmanaged(u8){};
    errdefer out.deinit(a);
    try out.appendSlice(a, "https://" ++ issuer_host ++ "/oauth/authorize?");
    try appendPairs(&out, a, &.{
        .{ "response_type", "code" },
        .{ "client_id", client_id },
        .{ "redirect_uri", redirect_uri },
        .{ "scope", scope },
        .{ "code_challenge", &pkce.challenge },
        .{ "code_challenge_method", "S256" },
        .{ "id_token_add_organizations", "true" },
        .{ "codex_cli_simplified_flow", "true" },
        .{ "state", &pkce.state },
        .{ "originator", originator },
    });
    return out.toOwnedSlice(a);
}

fn hexValue(c: u8) ?u8 {
    return switch (c) {
        '0'...'9' => c - '0',
        'a'...'f' => c - 'a' + 10,
        'A'...'F' => c - 'A' + 10,
        else => null,
    };
}

pub fn decodeComponent(a: std.mem.Allocator, s: []const u8) ![]u8 {
    const out = try a.alloc(u8, s.len);
    var n: usize = 0;
    var i: usize = 0;
    while (i < s.len) : (i += 1) {
        const c = s[i];
        if (c == '+') {
            out[n] = ' ';
        } else if (c == '%' and i + 2 < s.len and hexValue(s[i + 1]) != null and hexValue(s[i + 2]) != null) {
            out[n] = hexValue(s[i + 1]).? * 16 + hexValue(s[i + 2]).?;
            i += 2;
        } else {
            out[n] = c;
        }
        n += 1;
    }
    return a.realloc(out, n);
}

pub fn queryValue(target: []const u8, name: []const u8) ?[]const u8 {
    const q = std.mem.indexOfScalar(u8, target, '?') orelse return null;
    var it = std.mem.splitScalar(u8, target[q + 1 ..], '&');
    while (it.next()) |pair| {
        const eq = std.mem.indexOfScalar(u8, pair, '=') orelse continue;
        if (std.mem.eql(u8, pair[0..eq], name)) return pair[eq + 1 ..];
    }
    return null;
}

pub fn targetPath(target: []const u8) []const u8 {
    const q = std.mem.indexOfScalar(u8, target, '?') orelse return target;
    return target[0..q];
}

fn decodeClaims(a: std.mem.Allocator, jwt: []const u8) ?std.json.Parsed(std.json.Value) {
    var parts = std.mem.splitScalar(u8, jwt, '.');
    _ = parts.next() orelse return null;
    const payload = std.mem.trimRight(u8, parts.next() orelse return null, "=");
    const size = b64.Decoder.calcSizeForSlice(payload) catch return null;
    const raw = a.alloc(u8, size) catch return null;
    defer a.free(raw);
    b64.Decoder.decode(raw, payload) catch return null;
    return std.json.parseFromSlice(std.json.Value, a, raw, .{}) catch null;
}

pub fn jwtExpiry(a: std.mem.Allocator, jwt: []const u8) ?i64 {
    const parsed = decodeClaims(a, jwt) orelse return null;
    defer parsed.deinit();
    if (parsed.value != .object) return null;
    const exp = parsed.value.object.get("exp") orelse return null;
    return switch (exp) {
        .integer => |i| i,
        .float => |f| @intFromFloat(f),
        else => null,
    };
}

fn stringOf(v: ?std.json.Value) ?[]const u8 {
    const value = v orelse return null;
    return switch (value) {
        .string => |s| if (s.len > 0) s else null,
        else => null,
    };
}

pub fn accountId(a: std.mem.Allocator, jwt: []const u8) ?[]u8 {
    const parsed = decodeClaims(a, jwt) orelse return null;
    defer parsed.deinit();
    if (parsed.value != .object) return null;
    const claims = parsed.value.object;
    var found: ?[]const u8 = null;
    if (claims.get("https://api.openai.com/auth")) |auth| {
        if (auth == .object) found = stringOf(auth.object.get("chatgpt_account_id"));
    }
    if (found == null) found = stringOf(claims.get("https://api.openai.com/auth.chatgpt_account_id"));
    if (found == null) found = stringOf(claims.get("chatgpt_account_id"));
    return a.dupe(u8, found orelse return null) catch null;
}

pub fn planType(a: std.mem.Allocator, jwt: []const u8) ?[]u8 {
    const parsed = decodeClaims(a, jwt) orelse return null;
    defer parsed.deinit();
    if (parsed.value != .object) return null;
    const auth = parsed.value.object.get("https://api.openai.com/auth") orelse return null;
    if (auth != .object) return null;
    return a.dupe(u8, stringOf(auth.object.get("chatgpt_plan_type")) orelse return null) catch null;
}

pub const Tokens = struct {
    access_token: []u8,
    refresh_token: []u8,
    id_token: []u8,
    account_id: []u8,
    expires_at: i64,

    pub fn deinit(self: *Tokens, a: std.mem.Allocator) void {
        a.free(self.access_token);
        a.free(self.refresh_token);
        a.free(self.id_token);
        a.free(self.account_id);
        self.* = undefined;
    }
};

pub const Error = http.Error || error{ Rejected, BadResponse, NoAccount };

const TokenReply = struct {
    access_token: ?[]const u8 = null,
    refresh_token: ?[]const u8 = null,
    id_token: ?[]const u8 = null,
    expires_in: ?i64 = null,
};

fn postForm(a: std.mem.Allocator, cancel: *http.Cancel, pairs: []const [2][]const u8, body: *std.ArrayListUnmanaged(u8)) Error!void {
    var form = std.ArrayListUnmanaged(u8){};
    defer form.deinit(a);
    appendPairs(&form, a, pairs) catch return error.OutOfMemory;
    const status = try http.post(a, .{ .host = issuer_host, .path = token_path, .headers = form_headers, .body = form.items }, cancel, null, body);
    if (status < 200 or status >= 300) return error.Rejected;
}

pub fn tokensFromReply(a: std.mem.Allocator, body: []const u8, previous_refresh: ?[]const u8, previous_id: ?[]const u8, previous_account: ?[]const u8) Error!Tokens {
    const parsed = std.json.parseFromSlice(TokenReply, a, body, .{ .ignore_unknown_fields = true }) catch return error.BadResponse;
    defer parsed.deinit();
    const reply = parsed.value;
    const access = reply.access_token orelse return error.BadResponse;
    const refresh_token = reply.refresh_token orelse previous_refresh orelse return error.BadResponse;
    const id = reply.id_token orelse previous_id orelse "";
    const account = (if (id.len > 0) accountId(a, id) else null) orelse accountId(a, access) orelse
        (if (previous_account) |p| a.dupe(u8, p) catch return error.OutOfMemory else return error.NoAccount);
    errdefer a.free(account);
    const now = std.time.timestamp();
    const expires_at = jwtExpiry(a, access) orelse now + (reply.expires_in orelse 3600);
    const access_copy = a.dupe(u8, access) catch return error.OutOfMemory;
    errdefer a.free(access_copy);
    const refresh_copy = a.dupe(u8, refresh_token) catch return error.OutOfMemory;
    errdefer a.free(refresh_copy);
    const id_copy = a.dupe(u8, id) catch return error.OutOfMemory;
    return .{ .access_token = access_copy, .refresh_token = refresh_copy, .id_token = id_copy, .account_id = account, .expires_at = expires_at };
}

pub fn exchangeCode(a: std.mem.Allocator, cancel: *http.Cancel, code: []const u8, verifier: []const u8) Error!Tokens {
    var body = std.ArrayListUnmanaged(u8){};
    defer body.deinit(a);
    try postForm(a, cancel, &.{
        .{ "grant_type", "authorization_code" },
        .{ "code", code },
        .{ "redirect_uri", redirect_uri },
        .{ "client_id", client_id },
        .{ "code_verifier", verifier },
    }, &body);
    return tokensFromReply(a, body.items, null, null, null);
}

pub fn refresh(a: std.mem.Allocator, cancel: *http.Cancel, current: *const Tokens) Error!Tokens {
    var body = std.ArrayListUnmanaged(u8){};
    defer body.deinit(a);
    try postForm(a, cancel, &.{
        .{ "client_id", client_id },
        .{ "grant_type", "refresh_token" },
        .{ "refresh_token", current.refresh_token },
    }, &body);
    return tokensFromReply(a, body.items, current.refresh_token, current.id_token, current.account_id);
}

pub const refresh_margin_s: i64 = 60;

pub fn needsRefresh(tokens: *const Tokens, now: i64) bool {
    return now >= tokens.expires_at - refresh_margin_s;
}

const testing = std.testing;

test "pkce challenge matches the RFC 7636 example" {
    var out: [43]u8 = undefined;
    challengeFor("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk", &out);
    try testing.expectEqualStrings("E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM", &out);
    const pkce = Pkce.generate();
    var again: [43]u8 = undefined;
    challengeFor(&pkce.verifier, &again);
    try testing.expectEqualSlices(u8, &pkce.challenge, &again);
}

test "authorize url carries the codex parameters in order" {
    const a = testing.allocator;
    var pkce: Pkce = undefined;
    @memset(&pkce.verifier, 'v');
    @memset(&pkce.challenge, 'c');
    @memset(&pkce.state, 's');
    const url = try authorizeUrl(a, &pkce);
    defer a.free(url);
    const expected = "https://auth.openai.com/oauth/authorize?response_type=code&client_id=app_EMoamEEZ73f0CkXaXp7hrann" ++
        "&redirect_uri=http%3A%2F%2Flocalhost%3A1455%2Fauth%2Fcallback" ++
        "&scope=openid%20profile%20email%20offline_access%20api.connectors.read%20api.connectors.invoke" ++
        "&code_challenge=" ++ "c" ** 43 ++ "&code_challenge_method=S256&id_token_add_organizations=true" ++
        "&codex_cli_simplified_flow=true&state=" ++ "s" ** 43 ++ "&originator=codex_cli_rs";
    try testing.expectEqualStrings(expected, url);
}

test "callback query values are found and decoded" {
    const a = testing.allocator;
    const target = "/auth/callback?code=ac%2Fd+e&state=xyz&scope=a";
    try testing.expectEqualStrings("/auth/callback", targetPath(target));
    try testing.expectEqualStrings("xyz", queryValue(target, "state").?);
    try testing.expect(queryValue(target, "error") == null);
    const code = try decodeComponent(a, queryValue(target, "code").?);
    defer a.free(code);
    try testing.expectEqualStrings("ac/d e", code);
    const odd = try decodeComponent(a, "50%");
    defer a.free(odd);
    try testing.expectEqualStrings("50%", odd);
}

fn testJwt(a: std.mem.Allocator, claims: []const u8) ![]u8 {
    const size = b64.Encoder.calcSize(claims.len);
    const out = try a.alloc(u8, 4 + size + 4);
    @memcpy(out[0..4], "eyJ.");
    _ = b64.Encoder.encode(out[4 .. 4 + size], claims);
    @memcpy(out[4 + size ..], ".sig");
    return out;
}

test "jwt claims give the expiry and the chatgpt account" {
    const a = testing.allocator;
    const jwt = try testJwt(a, "{\"exp\":1700000000,\"https://api.openai.com/auth\":{\"chatgpt_account_id\":\"acc-1\"}}");
    defer a.free(jwt);
    try testing.expectEqual(@as(i64, 1700000000), jwtExpiry(a, jwt).?);
    const account = accountId(a, jwt).?;
    defer a.free(account);
    try testing.expectEqualStrings("acc-1", account);
    const flat = try testJwt(a, "{\"chatgpt_account_id\":\"acc-2\"}");
    defer a.free(flat);
    const second = accountId(a, flat).?;
    defer a.free(second);
    try testing.expectEqualStrings("acc-2", second);
    try testing.expect(accountId(a, "not-a-jwt") == null);
    const paid = try testJwt(a, "{\"https://api.openai.com/auth\":{\"chatgpt_plan_type\":\"plus\"}}");
    defer a.free(paid);
    const plan = planType(a, paid).?;
    defer a.free(plan);
    try testing.expectEqualStrings("plus", plan);
    try testing.expect(planType(a, jwt) == null);
}

test "a refresh reply without a new refresh token keeps the old one" {
    const a = testing.allocator;
    const access = try testJwt(a, "{\"exp\":1800000000,\"chatgpt_account_id\":\"acc-3\"}");
    defer a.free(access);
    const body = try std.fmt.allocPrint(a, "{{\"access_token\":\"{s}\",\"token_type\":\"Bearer\"}}", .{access});
    defer a.free(body);
    var tokens = try tokensFromReply(a, body, "old-refresh", "", null);
    defer tokens.deinit(a);
    try testing.expectEqualStrings("old-refresh", tokens.refresh_token);
    try testing.expectEqualStrings("acc-3", tokens.account_id);
    try testing.expectEqual(@as(i64, 1800000000), tokens.expires_at);
    try testing.expect(needsRefresh(&tokens, 1800000000 - 30));
    try testing.expect(!needsRefresh(&tokens, 1800000000 - 120));
    try testing.expectError(error.BadResponse, tokensFromReply(a, "{}", null, null, null));
}
