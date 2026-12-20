const std = @import("std");
const events = @import("events.zig");

pub const exit_signed_out: u32 = 3;
pub const exit_rate_limit: u32 = 5;
pub const exit_network: u32 = 6;
pub const exit_max_turns: u32 = 8;
pub const exit_credits: u32 = 10;

pub const max_detail = 300;
pub const max_message = 600;

pub const msg_open = "No se pudo abrir CommandCode. Revisa que esté instalado.";
pub const msg_signed_out = "Tu sesión de CommandCode se cerró. Envía tu mensaje otra vez para iniciar sesión en el navegador.";
pub const msg_rate_limit = "CommandCode llegó a su límite de uso por ahora. Inténtalo más tarde.";
pub const msg_network = "No hay conexión con CommandCode. Revisa tu internet y vuelve a intentarlo.";
pub const msg_credits = "Tu cuenta de CommandCode no tiene créditos suficientes.";
pub const msg_failed = "CommandCode no pudo responder. Vuelve a intentarlo.";
pub const msg_max_turns = "Llegué al límite de pasos para este mensaje. Escríbeme «continúa» para seguir.";

pub const Verdict = enum { success, max_turns, stopped, failed };

pub fn verdict(subtype: events.Subtype, code: u32, canceled: bool) Verdict {
    if (subtype == .success) return .success;
    if (subtype == .max_turns) return .max_turns;
    if (canceled) return .stopped;
    if (subtype == .none) {
        if (code == 0) return .success;
        if (code == exit_max_turns) return .max_turns;
    }
    return .failed;
}

pub fn headText(text: []const u8, max: usize) []const u8 {
    if (text.len <= max) return text;
    var end = max;
    while (end > 0 and (text[end] & 0xC0) == 0x80) end -= 1;
    return text[0..end];
}

pub fn tailText(text: []const u8, max: usize) []const u8 {
    if (text.len <= max) return text;
    var start = text.len - max;
    while (start < text.len and (text[start] & 0xC0) == 0x80) start += 1;
    return text[start..];
}

pub fn detailOf(buf: []u8, error_text: ?[]const u8, run_error: ?[]const u8, stderr: []const u8) []const u8 {
    if (nonEmpty(error_text)) |text| return cleanInto(buf, headText(text, max_detail));
    if (nonEmpty(run_error)) |text| return cleanInto(buf, headText(text, max_detail));
    return cleanInto(buf, tailText(std.mem.trim(u8, stderr, " \t\r\n"), max_detail));
}

pub fn failureText(buf: []u8, code: u32, detail: []const u8) []const u8 {
    if (code == exit_signed_out) return msg_signed_out;
    if (code == exit_rate_limit) return msg_rate_limit;
    if (code == exit_network) return msg_network;
    if (code == exit_credits) return msg_credits;
    if (detail.len == 0) return msg_failed;
    const text = std.fmt.bufPrint(buf, "{s} ({s})", .{ msg_failed, detail }) catch return msg_failed;
    return text;
}

fn nonEmpty(text: ?[]const u8) ?[]const u8 {
    const value = text orelse return null;
    const trimmed = std.mem.trim(u8, value, " \t\r\n");
    if (trimmed.len == 0) return null;
    return trimmed;
}

fn cleanInto(buf: []u8, text: []const u8) []const u8 {
    const n = @min(buf.len, text.len);
    for (text[0..n], 0..) |c, i| buf[i] = if (c < 0x20) ' ' else c;
    return std.mem.trim(u8, buf[0..n], " ");
}

test "the verdict reads the result line first and the exit code second" {
    try std.testing.expectEqual(Verdict.success, verdict(.success, 1, true));
    try std.testing.expectEqual(Verdict.max_turns, verdict(.max_turns, 0, false));
    try std.testing.expectEqual(Verdict.stopped, verdict(.failed, 1, true));
    try std.testing.expectEqual(Verdict.success, verdict(.none, 0, false));
    try std.testing.expectEqual(Verdict.max_turns, verdict(.none, exit_max_turns, false));
    try std.testing.expectEqual(Verdict.failed, verdict(.none, 1, false));
    try std.testing.expectEqual(Verdict.failed, verdict(.failed, 0, false));
}

test "failures explain themselves in Spanish with a short detail" {
    var buf: [max_message]u8 = undefined;
    try std.testing.expectEqualStrings(msg_rate_limit, failureText(&buf, exit_rate_limit, ""));
    try std.testing.expectEqualStrings("CommandCode no pudo responder. Vuelve a intentarlo. (boom)", failureText(&buf, 1, "boom"));
    try std.testing.expectEqualStrings(msg_failed, failureText(&buf, 1, ""));
}

test "details keep whole characters and turn control characters into spaces" {
    var buf: [max_detail]u8 = undefined;
    const ascii = [_]u8{'a'} ** 400;
    const wide = [_]u8{ 0xC3, 0xB1 } ** 200;
    try std.testing.expectEqual(@as(usize, max_detail), headText(&ascii, max_detail).len);
    try std.testing.expectEqual(@as(usize, max_detail), tailText(&ascii, max_detail).len);
    try std.testing.expectEqual(@as(usize, max_detail), headText(&wide, 301).len);
    try std.testing.expectEqualStrings("uno dos", cleanInto(&buf, "uno\ndos\t"));
}
