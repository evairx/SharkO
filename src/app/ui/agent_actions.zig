//! What an agent's tool call did, said in Spanish for the chat ("Agregó el
//! texto «Hola» en la diapositiva 2"), with the icon its row shows. It reads
//! the tool's name and its JSON arguments only, so every agent that drives
//! the slide editor with these tools gets the same rows.

const std = @import("std");
const chat_log = @import("chat_log.zig");
const ActionIcon = chat_log.ActionIcon;

pub const Described = struct { label: []const u8, icon: ActionIcon };

const max_quote = 40;

fn num(obj: std.json.ObjectMap, name: []const u8) ?i64 {
    const v = obj.get(name) orelse return null;
    return switch (v) {
        .integer => |i| i,
        .float => |f| if (std.math.isFinite(f)) @intFromFloat(@round(f)) else null,
        else => null,
    };
}

fn str(obj: std.json.ObjectMap, name: []const u8) ?[]const u8 {
    const v = obj.get(name) orelse return null;
    return switch (v) {
        .string => |s| s,
        else => null,
    };
}

/// Emoji and pictographs: the app's Lato fonts have no glyph for them, so a
/// quote leaves them out instead of showing an empty box.
fn noGlyph(cp: u21) bool {
    return (cp >= 0x1F000 and cp <= 0x1FAFF) or (cp >= 0x2600 and cp <= 0x27BF) or
        (cp >= 0x2B00 and cp <= 0x2BFF) or (cp >= 0xFE00 and cp <= 0xFE0F) or
        cp == 0x200D or cp == 0x20E3 or (cp >= 0xE0020 and cp <= 0xE007F);
}

/// The first line of `s`, at most `max_quote` characters, with "…" when cut,
/// without the characters the font cannot draw.
fn quote(buf: []u8, s: []const u8) []const u8 {
    const line_end = std.mem.indexOfAny(u8, s, "\r\n") orelse s.len;
    const line = std.mem.trim(u8, s[0..line_end], " \t");
    var clean: [4 * max_quote + 8]u8 = undefined;
    var n: usize = 0;
    var chars: usize = 0;
    var i: usize = 0;
    while (i < line.len and chars < max_quote) {
        const len = @min(std.unicode.utf8ByteSequenceLength(line[i]) catch 1, line.len - i);
        const bytes = line[i .. i + len];
        i += len;
        const cp = std.unicode.utf8Decode(bytes) catch 0xFFFD;
        if (noGlyph(cp)) continue;
        if (cp == ' ' and (n == 0 or clean[n - 1] == ' ')) continue;
        if (n + len > clean.len) break;
        @memcpy(clean[n .. n + len], bytes);
        n += len;
        chars += 1;
    }
    const cut = i < line.len or line_end < s.len;
    const kept = std.mem.trimRight(u8, clean[0..n], " \t");
    return std.fmt.bufPrint(buf, "{s}{s}", .{ kept, if (cut) "…" else "" }) catch buf[0..0];
}

fn onSlide(buf: []u8, obj: ?std.json.ObjectMap) []const u8 {
    const o = obj orelse return "";
    const n = num(o, "slide") orelse return "";
    return std.fmt.bufPrint(buf, " en la diapositiva {d}", .{n}) catch "";
}

fn shapeName(kind: []const u8) []const u8 {
    const names = [_][2][]const u8{
        .{ "rect", "un rectángulo" },          .{ "ellipse", "una elipse" },   .{ "triangle", "un triángulo" },
        .{ "right_triangle", "un triángulo" }, .{ "diamond", "un rombo" },     .{ "pentagon", "un pentágono" },
        .{ "hexagon", "un hexágono" },         .{ "octagon", "un octágono" }, .{ "star", "una estrella" },
        .{ "arrow_right", "una flecha" },       .{ "chevron", "un chevrón" },  .{ "heart", "un corazón" },
        .{ "line", "una línea" },
    };
    for (names) |n| if (std.mem.eql(u8, n[0], kind)) return n[1];
    return "una forma";
}

/// The fields update_element changes, in words ("el texto", "el color").
fn changes(buf: []u8, o: std.json.ObjectMap) []const u8 {
    const words = [_][2][]const u8{
        .{ "x", "la posición" },        .{ "y", "la posición" },        .{ "w", "el tamaño" },                .{ "h", "el tamaño" },
        .{ "rot", "el giro" },           .{ "opacity", "la opacidad" },   .{ "fill", "el fondo" },               .{ "color", "el color" },
        .{ "stroke_color", "el borde" }, .{ "stroke_width", "el borde" }, .{ "radius", "las esquinas" },         .{ "size", "el tamaño de letra" },
        .{ "bold", "el estilo" },        .{ "italic", "el estilo" },      .{ "underline", "el estilo" },         .{ "font", "la fuente" },
        .{ "align", "la alineación" },  .{ "anchor", "la alineación" }, .{ "line_height", "el interlineado" }, .{ "svg", "el dibujo" },
        .{ "fit", "el ajuste" },
    };
    var picked: [3][]const u8 = undefined;
    var n: usize = 0;
    for (words) |wd| {
        if (o.get(wd[0]) == null) continue;
        var seen = false;
        for (picked[0..n]) |p| seen = seen or std.mem.eql(u8, p, wd[1]);
        if (seen) continue;
        if (n == picked.len) break;
        picked[n] = wd[1];
        n += 1;
    }
    return switch (n) {
        0 => "",
        1 => std.fmt.bufPrint(buf, "{s}", .{picked[0]}) catch "",
        2 => std.fmt.bufPrint(buf, "{s} y {s}", .{ picked[0], picked[1] }) catch "",
        else => std.fmt.bufPrint(buf, "{s}, {s} y {s}", .{ picked[0], picked[1], picked[2] }) catch "",
    };
}

/// The chat's row for a tool call. `buf` holds the label.
pub fn describe(a: std.mem.Allocator, buf: []u8, name: []const u8, args: []const u8) Described {
    const parsed = std.json.parseFromSlice(std.json.Value, a, args, .{}) catch null;
    defer if (parsed) |p| p.deinit();
    const obj: ?std.json.ObjectMap = if (parsed) |p| switch (p.value) {
        .object => |o| o,
        else => null,
    } else null;
    var sb: [40]u8 = undefined;
    var qb: [max_quote * 4 + 8]u8 = undefined;
    const slide = onSlide(&sb, obj);
    const eq = std.mem.eql;
    const fmt = std.fmt.bufPrint;
    if (eq(u8, name, "request_user_input")) return askLabel(buf, &qb, obj);
    if (eq(u8, name, "get_deck")) {
        const n = if (obj) |o| num(o, "slide") else null;
        if (n) |k| return .{ .label = fmt(buf, "Revisó la diapositiva {d}", .{k}) catch "Revisó la diapositiva", .icon = .read };
        return .{ .label = "Revisó la presentación", .icon = .read };
    }
    if (eq(u8, name, "get_slide_screenshot")) {
        const n = if (obj) |o| num(o, "slide") else null;
        if (n) |k| return .{ .label = fmt(buf, "Miró cómo quedó la diapositiva {d}", .{k}) catch "Miró cómo quedó la diapositiva", .icon = .photo };
        return .{ .label = "Miró cómo quedó la diapositiva", .icon = .photo };
    }
    if (eq(u8, name, "add_slide")) return .{ .label = "Agregó una diapositiva", .icon = .slide };
    if (eq(u8, name, "delete_slide")) return .{ .label = fmt(buf, "Eliminó{s}", .{if (slide.len > 0) slide[3..] else " una diapositiva"}) catch "Eliminó una diapositiva", .icon = .delete };
    if (eq(u8, name, "duplicate_slide")) return .{ .label = fmt(buf, "Duplicó{s}", .{if (slide.len > 0) slide[3..] else " una diapositiva"}) catch "Duplicó una diapositiva", .icon = .duplicate };
    if (eq(u8, name, "move_slide")) {
        const o = obj orelse return .{ .label = "Movió una diapositiva", .icon = .move };
        const from = num(o, "from") orelse return .{ .label = "Movió una diapositiva", .icon = .move };
        const to = num(o, "to") orelse return .{ .label = "Movió una diapositiva", .icon = .move };
        return .{ .label = fmt(buf, "Movió la diapositiva {d} a la posición {d}", .{ from, to }) catch "Movió una diapositiva", .icon = .move };
    }
    if (eq(u8, name, "select_slide")) return .{ .label = fmt(buf, "Abrió{s}", .{if (slide.len > 0) slide[3..] else " una diapositiva"}) catch "Abrió una diapositiva", .icon = .slide };
    if (eq(u8, name, "set_slide_background")) {
        const color = if (obj) |o| str(o, "color") orelse "" else "";
        if (eq(u8, color, "theme")) return .{ .label = fmt(buf, "Puso el fondo del tema{s}", .{slide}) catch "Cambió el fondo", .icon = .background };
        if (color.len > 0 and color.len <= 9) return .{ .label = fmt(buf, "Cambió el fondo{s} a {s}", .{ slide, color }) catch "Cambió el fondo", .icon = .background };
        return .{ .label = fmt(buf, "Cambió el fondo{s}", .{slide}) catch "Cambió el fondo", .icon = .background };
    }
    if (eq(u8, name, "add_text")) {
        const text = if (obj) |o| str(o, "text") orelse "" else "";
        if (text.len > 0) return .{ .label = fmt(buf, "Agregó el texto «{s}»{s}", .{ quote(&qb, text), slide }) catch "Agregó un texto", .icon = .text };
        return .{ .label = fmt(buf, "Agregó un texto{s}", .{slide}) catch "Agregó un texto", .icon = .text };
    }
    if (eq(u8, name, "add_shape")) {
        const kind = if (obj) |o| str(o, "kind") orelse "" else "";
        return .{ .label = fmt(buf, "Agregó {s}{s}", .{ shapeName(kind), slide }) catch "Agregó una forma", .icon = .shape };
    }
    if (eq(u8, name, "add_svg")) return .{ .label = fmt(buf, "Agregó un ícono{s}", .{slide}) catch "Agregó un ícono", .icon = .vector };
    if (eq(u8, name, "add_image")) return .{ .label = fmt(buf, "Agregó una imagen{s}", .{slide}) catch "Agregó una imagen", .icon = .photo };
    if (eq(u8, name, "copy_element")) return .{ .label = fmt(buf, "Copió un elemento{s}", .{slide}) catch "Copió un elemento", .icon = .duplicate };
    if (eq(u8, name, "update_element")) {
        const o = obj orelse return .{ .label = "Editó un elemento", .icon = .edit };
        if (str(o, "text")) |text| return .{ .label = fmt(buf, "Cambió el texto a «{s}»{s}", .{ quote(&qb, text), slide }) catch "Cambió un texto", .icon = .text };
        var cb: [96]u8 = undefined;
        const what = changes(&cb, o);
        if (what.len > 0) return .{ .label = fmt(buf, "Ajustó {s} de un elemento{s}", .{ what, slide }) catch "Editó un elemento", .icon = .edit };
        return .{ .label = fmt(buf, "Editó un elemento{s}", .{slide}) catch "Editó un elemento", .icon = .edit };
    }
    if (eq(u8, name, "delete_element")) return .{ .label = fmt(buf, "Eliminó un elemento{s}", .{slide}) catch "Eliminó un elemento", .icon = .delete };
    if (eq(u8, name, "reorder_element")) {
        const order = if (obj) |o| str(o, "order") orelse "" else "";
        const where = if (eq(u8, order, "front")) "al frente" else if (eq(u8, order, "back")) "al fondo" else if (eq(u8, order, "forward")) "una capa adelante" else if (eq(u8, order, "backward")) "una capa atrás" else "de capa";
        return .{ .label = fmt(buf, "Movió un elemento {s}{s}", .{ where, slide }) catch "Cambió el orden", .icon = .order };
    }
    if (cliLabel(buf, &qb, name, obj)) |described| return described;
    return .{ .label = fmt(buf, "Usó {s}", .{name[0..@min(name.len, 48)]}) catch "Usó una herramienta", .icon = .other };
}

/// The row of a question to the user: "Te pregunta «¿…?»" while it waits
/// (the tool's own arguments), "Preguntó «¿…?» · Elegiste «…»" once
/// answered (the summary the app put in its place, see ask.zig).
fn askLabel(buf: []u8, qb: []u8, obj: ?std.json.ObjectMap) Described {
    const icon: ActionIcon = .ask;
    const o = obj orelse return .{ .label = "Te hizo una pregunta", .icon = icon };
    if (str(o, "question")) |q| {
        const qq = quote(qb, q);
        var ab: [max_quote * 4 + 8]u8 = undefined;
        if (str(o, "answer")) |ans| return .{ .label = std.fmt.bufPrint(buf, "Preguntó «{s}» · Respondiste «{s}»", .{ qq, quote(&ab, ans) }) catch "Respondiste su pregunta", .icon = icon };
        return .{ .label = std.fmt.bufPrint(buf, "Preguntó «{s}» · La omitiste", .{qq}) catch "Omitiste su pregunta", .icon = icon };
    }
    const list = switch (o.get("questions") orelse return .{ .label = "Te hizo una pregunta", .icon = icon }) {
        .array => |l| l.items,
        else => return .{ .label = "Te hizo una pregunta", .icon = icon },
    };
    if (list.len == 0) return .{ .label = "Te hizo una pregunta", .icon = icon };
    const first = switch (list[0]) {
        .object => |x| x,
        else => return .{ .label = "Te hizo una pregunta", .icon = icon },
    };
    const q = str(first, "question") orelse return .{ .label = "Te hizo una pregunta", .icon = icon };
    return .{ .label = std.fmt.bufPrint(buf, "Te pregunta «{s}»", .{quote(qb, q)}) catch "Te hizo una pregunta", .icon = icon };
}

fn arg(obj: ?std.json.ObjectMap, names: []const []const u8) []const u8 {
    const o = obj orelse return "";
    for (names) |name| {
        const s = str(o, name) orelse continue;
        if (s.len > 0) return s;
    }
    return "";
}

fn count(obj: ?std.json.ObjectMap, name: []const u8) usize {
    const o = obj orelse return 0;
    return switch (o.get(name) orelse return 0) {
        .array => |l| l.items.len,
        else => 0,
    };
}

fn baseName(s: []const u8) []const u8 {
    const trimmed = std.mem.trimRight(u8, s, "\\/");
    const cut = std.mem.lastIndexOfAny(u8, trimmed, "\\/") orelse return trimmed;
    return trimmed[cut + 1 ..];
}

fn hostOf(url: []const u8) []const u8 {
    const after = if (std.mem.indexOf(u8, url, "://")) |i| url[i + 3 ..] else url;
    const end = std.mem.indexOfAny(u8, after, "/?#") orelse after.len;
    const authority = after[0..end];
    const at = std.mem.lastIndexOfScalar(u8, authority, '@') orelse return authority;
    return authority[at + 1 ..];
}

fn quoted(buf: []u8, qb: []u8, comptime prefix: []const u8, text: []const u8, fallback: []const u8, icon: ActionIcon) Described {
    if (text.len == 0) return .{ .label = fallback, .icon = icon };
    return .{ .label = std.fmt.bufPrint(buf, prefix ++ " «{s}»", .{quote(qb, text)}) catch fallback, .icon = icon };
}

fn cliLabel(buf: []u8, qb: []u8, name: []const u8, obj: ?std.json.ObjectMap) ?Described {
    const eq = std.mem.eql;
    if (eq(u8, name, "read_file")) {
        const path = arg(obj, &.{ "file_path", "path" });
        const n = count(obj, "paths");
        if (path.len == 0 and n > 1) return .{ .label = std.fmt.bufPrint(buf, "Leyó {d} archivos", .{n}) catch "Leyó archivos", .icon = .read };
        return quoted(buf, qb, "Leyó", baseName(path), "Leyó un archivo", .read);
    }
    if (eq(u8, name, "read_directory")) return quoted(buf, qb, "Revisó la carpeta", baseName(arg(obj, &.{ "path", "file_path" })), "Revisó una carpeta", .read);
    if (eq(u8, name, "glob")) return quoted(buf, qb, "Buscó archivos", arg(obj, &.{"pattern"}), "Buscó archivos", .read);
    if (eq(u8, name, "grep")) return quoted(buf, qb, "Buscó", arg(obj, &.{"pattern"}), "Buscó en los archivos", .read);
    if (eq(u8, name, "write_file")) return quoted(buf, qb, "Escribió", baseName(arg(obj, &.{ "file_path", "path" })), "Escribió un archivo", .edit);
    if (eq(u8, name, "edit_file")) return quoted(buf, qb, "Editó", baseName(arg(obj, &.{ "file_path", "path" })), "Editó un archivo", .edit);
    if (eq(u8, name, "shell_command") or eq(u8, name, "powershell")) return quoted(buf, qb, "Ejecutó", arg(obj, &.{ "description", "command" }), "Ejecutó un comando", .other);
    if (eq(u8, name, "shell_output") or eq(u8, name, "monitor_command") or eq(u8, name, "shell_tasks")) return .{ .label = "Revisó un comando", .icon = .other };
    if (eq(u8, name, "kill_shell")) return .{ .label = "Detuvo un comando", .icon = .other };
    if (eq(u8, name, "web_search")) return quoted(buf, qb, "Buscó en la web", arg(obj, &.{"query"}), "Buscó en la web", .read);
    if (eq(u8, name, "web_fetch")) return quoted(buf, qb, "Leyó", hostOf(arg(obj, &.{"url"})), "Leyó una página web", .read);
    if (eq(u8, name, "agent")) return quoted(buf, qb, "Delegó", arg(obj, &.{"description"}), "Delegó una tarea", .other);
    if (eq(u8, name, "activate_skill")) return .{ .label = "Usó una habilidad", .icon = .other };
    return null;
}

pub const ParsedPlan = struct {
    entries: [chat_log.max_plan_items]chat_log.PlanEntry = undefined,
    len: usize = 0,
    parsed: ?std.json.Parsed(std.json.Value) = null,

    pub fn deinit(self: *ParsedPlan) void {
        if (self.parsed) |p| p.deinit();
    }

    pub fn items(self: *const ParsedPlan) []const chat_log.PlanEntry {
        return self.entries[0..self.len];
    }
};

/// update_plan's arguments ({"plan":[{"step","status"}]}) as plan items;
/// the texts point into the parsed JSON, kept until `deinit`.
pub fn parsePlan(a: std.mem.Allocator, args: []const u8) ParsedPlan {
    var out = ParsedPlan{};
    out.parsed = std.json.parseFromSlice(std.json.Value, a, args, .{}) catch return out;
    const root = switch (out.parsed.?.value) {
        .object => |o| o,
        else => return out,
    };
    const list = switch (root.get("plan") orelse return out) {
        .array => |l| l.items,
        else => return out,
    };
    for (list) |item| {
        if (out.len == out.entries.len) break;
        const o = switch (item) {
            .object => |o| o,
            else => continue,
        };
        const step = str(o, "step") orelse continue;
        const st = str(o, "status") orelse "pending";
        const status: chat_log.PlanStatus = if (std.mem.eql(u8, st, "completed")) .completed else if (std.mem.eql(u8, st, "in_progress")) .in_progress else .pending;
        out.entries[out.len] = .{ .status = status, .text = step };
        out.len += 1;
    }
    return out;
}

const testing = std.testing;

fn label(name: []const u8, args: []const u8) ![]const u8 {
    const S = struct {
        var buf: [200]u8 = undefined;
    };
    return describe(testing.allocator, &S.buf, name, args).label;
}

test "tool calls read like what a person did on the slide" {
    try testing.expectEqualStrings("Revisó la presentación", try label("get_deck", "{}"));
    try testing.expectEqualStrings("Revisó la diapositiva 2", try label("get_deck", "{\"slide\":2}"));
    try testing.expectEqualStrings("Miró cómo quedó la diapositiva 3", try label("get_slide_screenshot", "{\"slide\":3}"));
    try testing.expectEqualStrings("Agregó el texto «Informe escolar» en la diapositiva 1", try label("add_text", "{\"text\":\"Informe escolar\",\"slide\":1}"));
    try testing.expectEqualStrings("Agregó una estrella en la diapositiva 3", try label("add_shape", "{\"kind\":\"star\",\"slide\":3}"));
    try testing.expectEqualStrings("Cambió el fondo en la diapositiva 2 a #0B2E49", try label("set_slide_background", "{\"slide\":2,\"color\":\"#0B2E49\"}"));
    try testing.expectEqualStrings("Ajustó la posición y el color de un elemento", try label("update_element", "{\"id\":4,\"x\":10,\"y\":20,\"color\":\"#fff\"}"));
    try testing.expectEqualStrings("Eliminó la diapositiva 4", try label("delete_slide", "{\"slide\":4}"));
    try testing.expectEqualStrings("Movió la diapositiva 1 a la posición 3", try label("move_slide", "{\"from\":1,\"to\":3}"));
    try testing.expectEqualStrings("Usó magic", try label("magic", "not json"));
    try testing.expectEqualStrings("Te pregunta «¿Qué texto cambio?»", try label("request_user_input", "{\"questions\":[{\"id\":\"a\",\"question\":\"¿Qué texto cambio?\",\"options\":[]}]}"));
    try testing.expectEqualStrings("Preguntó «¿Qué texto cambio?» · Respondiste «El título»", try label("request_user_input", "{\"question\":\"¿Qué texto cambio?\",\"answer\":\"El título\",\"count\":1}"));
    try testing.expectEqualStrings("Preguntó «¿Qué tono?» · La omitiste", try label("request_user_input", "{\"question\":\"¿Qué tono?\",\"skipped\":true,\"count\":1}"));
}

test "long texts are cut to their first line" {
    const t = try label("add_text", "{\"text\":\"Una línea muy larga que sigue y sigue sin parar nunca jamás\\nsegunda\"}");
    try testing.expect(std.mem.endsWith(u8, t, "…»"));
    try testing.expect(std.mem.indexOf(u8, t, "segunda") == null);
}

test "Command Code's own tools read like what they did" {
    try testing.expectEqualStrings("Leyó «main.zig»", try label("read_file", "{\"file_path\":\"src/main.zig\"}"));
    try testing.expectEqualStrings("Leyó 3 archivos", try label("read_file", "{\"paths\":[\"a.md\",\"b.md\",\"c.md\"]}"));
    try testing.expectEqualStrings("Leyó un archivo", try label("read_file", "no es json"));
    try testing.expectEqualStrings("Revisó la carpeta «diapositivas»", try label("read_directory", "{\"path\":\"C:\\\\proy\\\\diapositivas\\\\\"}"));
    try testing.expectEqualStrings("Buscó archivos «**/*.zig»", try label("glob", "{\"pattern\":\"**/*.zig\"}"));
    try testing.expectEqualStrings("Buscó «TODO»", try label("grep", "{\"pattern\":\"TODO\"}"));
    try testing.expectEqualStrings("Escribió «resumen.md»", try label("write_file", "{\"file_path\":\"notas/resumen.md\",\"content\":\"hola\"}"));
    try testing.expectEqualStrings("Editó «ui.zig»", try label("edit_file", "{\"file_path\":\"src/app/ui.zig\"}"));
    try testing.expectEqualStrings("Ejecutó «Ejecuta las pruebas»", try label("shell_command", "{\"command\":\"zig build test\",\"description\":\"Ejecuta las pruebas\"}"));
    try testing.expectEqualStrings("Ejecutó «dir /b…»", try label("powershell", "{\"command\":\"dir /b\\nexit\"}"));
    try testing.expectEqualStrings("Revisó un comando", try label("shell_output", "{}"));
    try testing.expectEqualStrings("Detuvo un comando", try label("kill_shell", "{}"));
    try testing.expectEqualStrings("Buscó en la web «sharko slides»", try label("web_search", "{\"query\":\"sharko slides\"}"));
    try testing.expectEqualStrings("Leyó «example.com»", try label("web_fetch", "{\"url\":\"https://example.com/docs/page?x=1\"}"));
    try testing.expectEqualStrings("Delegó «Revisar el diseño»", try label("agent", "{\"description\":\"Revisar el diseño\"}"));
    try testing.expectEqualStrings("Usó una habilidad", try label("activate_skill", "{\"name\":\"pdf\"}"));
}

test "the plan's items keep their order and status" {
    var p = parsePlan(testing.allocator, "{\"explanation\":\"x\",\"plan\":[{\"step\":\"Leer\",\"status\":\"completed\"},{\"step\":\"Editar\",\"status\":\"in_progress\"},{\"step\":\"Revisar\",\"status\":\"pending\"}]}");
    defer p.deinit();
    try testing.expectEqual(@as(usize, 3), p.items().len);
    try testing.expectEqual(chat_log.PlanStatus.in_progress, p.items()[1].status);
    try testing.expectEqualStrings("Revisar", p.items()[2].text);
    var bad = parsePlan(testing.allocator, "nope");
    defer bad.deinit();
    try testing.expectEqual(@as(usize, 0), bad.items().len);
}

test "a quote leaves out the emoji the font cannot draw" {
    var buf: [200]u8 = undefined;
    try std.testing.expectEqualStrings("Hablemos", quote(&buf, "Hablemos 👋"));
    try std.testing.expectEqualStrings("Ideas que brillan", quote(&buf, "✨ Ideas ✨ que brillan"));
}
