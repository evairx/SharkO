//! What a typed text is, so one field takes a link, an email, a phone
//! number or plain text, and what goes in the QR for each: a link gets
//! `https://` when it has no scheme, an email `mailto:`, a phone `tel:`.
//! Text that already starts with a QR scheme (WIFI:, SMSTO:, geo:,
//! BEGIN:VCARD...) goes in as it is.

const std = @import("std");

pub const Kind = enum(u8) { empty, url, email, phone, wifi, contact, sms, location, text };

pub fn label(k: Kind) []const u8 {
    return switch (k) {
        .empty => "",
        .url => "Enlace",
        .email => "Correo",
        .phone => "Teléfono",
        .wifi => "Wi-Fi",
        .contact => "Contacto",
        .sms => "SMS",
        .location => "Ubicación",
        .text => "Texto",
    };
}

fn startsWithI(s: []const u8, p: []const u8) bool {
    return s.len >= p.len and std.ascii.eqlIgnoreCase(s[0..p.len], p);
}

fn hasSpace(s: []const u8) bool {
    for (s) |c| if (std.ascii.isWhitespace(c)) return true;
    return false;
}

/// A host like `example.com` or `www.duoc.cl`: labels of letters, digits
/// and hyphens, at least one dot, and a top-level part of two or more
/// letters.
fn isHost(h: []const u8) bool {
    if (h.len < 4) return false;
    var it = std.mem.splitScalar(u8, h, '.');
    var parts: usize = 0;
    var last: []const u8 = "";
    while (it.next()) |part| {
        if (part.len == 0 or part.len > 63) return false;
        if (part[0] == '-' or part[part.len - 1] == '-') return false;
        for (part) |c| if (!(std.ascii.isAlphanumeric(c) or c == '-' or c >= 0x80)) return false;
        parts += 1;
        last = part;
    }
    if (parts < 2 or last.len < 2) return false;
    for (last) |c| if (!(std.ascii.isAlphabetic(c) or c >= 0x80)) return false;
    return true;
}

fn looksUrl(s: []const u8) bool {
    if (startsWithI(s, "http://") or startsWithI(s, "https://")) return s.len > 8;
    if (hasSpace(s) or std.mem.indexOfScalar(u8, s, '@') != null) return false;
    const end = std.mem.indexOfAny(u8, s, "/?#") orelse s.len;
    var host = s[0..end];
    if (std.mem.lastIndexOfScalar(u8, host, ':')) |c| {
        for (host[c + 1 ..]) |d| if (!std.ascii.isDigit(d)) return false;
        host = host[0..c];
    }
    return isHost(host);
}

fn looksEmail(s: []const u8) bool {
    if (startsWithI(s, "mailto:")) return true;
    if (hasSpace(s)) return false;
    const at = std.mem.indexOfScalar(u8, s, '@') orelse return false;
    if (at == 0 or std.mem.indexOfScalarPos(u8, s, at + 1, '@') != null) return false;
    return isHost(s[at + 1 ..]);
}

fn looksPhone(s: []const u8) bool {
    if (startsWithI(s, "tel:")) return true;
    var digits: usize = 0;
    for (s, 0..) |c, i| {
        if (std.ascii.isDigit(c)) {
            digits += 1;
        } else if (c == '+') {
            if (i != 0) return false;
        } else if (!(c == ' ' or c == '-' or c == '(' or c == ')' or c == '.')) return false;
    }
    return digits >= 6 and digits <= 15;
}

pub fn detect(input: []const u8) Kind {
    const s = std.mem.trim(u8, input, " \t\r\n");
    if (s.len == 0) return .empty;
    if (startsWithI(s, "WIFI:")) return .wifi;
    if (startsWithI(s, "BEGIN:VCARD") or startsWithI(s, "MECARD:")) return .contact;
    if (startsWithI(s, "SMSTO:") or startsWithI(s, "sms:")) return .sms;
    if (startsWithI(s, "geo:")) return .location;
    if (looksEmail(s)) return .email;
    if (looksUrl(s)) return .url;
    if (looksPhone(s)) return .phone;
    return .text;
}

/// What goes in the QR for `input`, written to `out` (at least as long as
/// the input plus 8). Returns the slice of `out` used.
pub fn payload(input: []const u8, out: []u8) []const u8 {
    const s = std.mem.trim(u8, input, " \t\r\n");
    var n: usize = 0;
    const put = struct {
        fn f(o: []u8, at: *usize, b: []const u8) void {
            const k = @min(b.len, o.len - at.*);
            @memcpy(o[at.*..][0..k], b[0..k]);
            at.* += k;
        }
    }.f;
    switch (detect(s)) {
        .empty => return out[0..0],
        .url => {
            if (!(startsWithI(s, "http://") or startsWithI(s, "https://"))) put(out, &n, "https://");
            put(out, &n, s);
        },
        .email => {
            if (!startsWithI(s, "mailto:")) put(out, &n, "mailto:");
            put(out, &n, s);
        },
        .phone => {
            if (startsWithI(s, "tel:")) {
                put(out, &n, s);
            } else {
                put(out, &n, "tel:");
                for (s) |c| if (std.ascii.isDigit(c) or c == '+') put(out, &n, &.{c});
            }
        },
        else => put(out, &n, s),
    }
    return out[0..n];
}

test "a typed text is read as what it looks like" {
    const t = std.testing;
    try t.expectEqual(Kind.url, detect("https://www.qrcode-monkey.com"));
    try t.expectEqual(Kind.url, detect("duoc.cl/carreras?x=1"));
    try t.expectEqual(Kind.url, detect("www.example.com"));
    try t.expectEqual(Kind.url, detect("localhost.dev:8080/a"));
    try t.expectEqual(Kind.email, detect("evair@example.com"));
    try t.expectEqual(Kind.email, detect("mailto:a@b.co"));
    try t.expectEqual(Kind.phone, detect("+56 9 1234 5678"));
    try t.expectEqual(Kind.phone, detect("(2) 2345-6789"));
    try t.expectEqual(Kind.text, detect("Hola mundo"));
    try t.expectEqual(Kind.text, detect("v1.2"));
    try t.expectEqual(Kind.text, detect("12345"));
    try t.expectEqual(Kind.wifi, detect("WIFI:T:WPA;S:Casa;P:clave;;"));
    try t.expectEqual(Kind.empty, detect("   "));
}

test "the QR gets the scheme each kind needs" {
    var buf: [128]u8 = undefined;
    try std.testing.expectEqualStrings("https://duoc.cl", payload(" duoc.cl ", &buf));
    try std.testing.expectEqualStrings("http://a.io", payload("http://a.io", &buf));
    try std.testing.expectEqualStrings("mailto:e@x.com", payload("e@x.com", &buf));
    try std.testing.expectEqualStrings("tel:+56912345678", payload("+56 9 1234 5678", &buf));
    try std.testing.expectEqualStrings("Hola mundo", payload("Hola mundo", &buf));
}
