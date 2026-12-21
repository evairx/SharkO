const std = @import("std");

pub const max_detail = 300;
pub const max_message = 600;

pub const msg_open = "No se pudo abrir Antigravity. Revisa que la CLI de Antigravity (agy) esté instalada.";
pub const msg_signed_out = "Antigravity no tiene la sesión iniciada. Cierra SharkO, abre la terminal, escribe agy e inicia sesión. Después vuelve a abrir SharkO.";
pub const msg_failed = "Antigravity no pudo responder. Vuelve a intentarlo.";
pub const msg_refused = "Antigravity no quiso responder a este mensaje.";
pub const msg_no_tools = "Antigravity no pudo conectarse al editor de diapositivas. Envía tu mensaje otra vez: vuelvo a conectarlo.";
pub const msg_max_turns = "Llegué al límite de pasos para este mensaje. Escríbeme «continúa» para seguir.";

/// How a prompt turn ended (ACP stopReason).
pub const Stop = enum { done, limit, stopped, refused };

pub fn stopOf(reason: []const u8) Stop {
    if (std.mem.eql(u8, reason, "cancelled")) return .stopped;
    if (std.mem.eql(u8, reason, "refusal")) return .refused;
    if (std.mem.eql(u8, reason, "max_tokens") or std.mem.eql(u8, reason, "max_turn_requests")) return .limit;
    return .done;
}

/// The failure message with a short detail of what the CLI said.
pub fn failureText(buf: []u8, detail: []const u8) []const u8 {
    var clean_buf: [max_detail]u8 = undefined;
    const clean = cleanInto(&clean_buf, headText(std.mem.trim(u8, detail, " \t\r\n"), max_detail));
    if (clean.len == 0) return msg_failed;
    return std.fmt.bufPrint(buf, "{s} ({s})", .{ msg_failed, clean }) catch msg_failed;
}

/// The last non-empty line of the CLI's stderr.
pub fn lastLine(text: []const u8) []const u8 {
    var rest = std.mem.trimRight(u8, text, " \t\r\n");
    if (std.mem.lastIndexOfScalar(u8, rest, '\n')) |at| rest = rest[at + 1 ..];
    return std.mem.trim(u8, rest, " \t\r");
}

fn headText(text: []const u8, max: usize) []const u8 {
    if (text.len <= max) return text;
    var end = max;
    while (end > 0 and (text[end] & 0xC0) == 0x80) end -= 1;
    return text[0..end];
}

fn cleanInto(buf: []u8, text: []const u8) []const u8 {
    const n = @min(buf.len, text.len);
    for (text[0..n], 0..) |c, i| buf[i] = if (c < 0x20) ' ' else c;
    return std.mem.trim(u8, buf[0..n], " ");
}

test "stop reasons map to how the turn ends" {
    try std.testing.expectEqual(Stop.done, stopOf("end_turn"));
    try std.testing.expectEqual(Stop.stopped, stopOf("cancelled"));
    try std.testing.expectEqual(Stop.refused, stopOf("refusal"));
    try std.testing.expectEqual(Stop.limit, stopOf("max_turn_requests"));
}

test "failures carry a short clean detail" {
    var buf: [max_message]u8 = undefined;
    try std.testing.expectEqualStrings(msg_failed, failureText(&buf, "  "));
    try std.testing.expectEqualStrings("Antigravity no pudo responder. Vuelve a intentarlo. (boom now)", failureText(&buf, "boom\tnow"));
    try std.testing.expectEqualStrings("adiós", lastLine("uno\ndos\nadiós\n"));
}
