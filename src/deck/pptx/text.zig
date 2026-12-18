const std = @import("std");
const model = @import("../model.zig");
const xml = @import("xml.zig");
const Rels = @import("rels.zig").Rels;

const Buf = xml.Buf;
const Err = xml.Err;

pub const line_ratio: f32 = 1.2;

pub const Env = struct {
    scale: f64,
    opacity: f32,
    rels: *Rels,
    font: []const u8,
};

fn styleAt(t: *const model.Text, p: usize) *const model.RunStyle {
    for (t.runs.items) |*r| {
        if (p >= r.start and p < @as(usize, r.start) + r.len) return &r.style;
    }
    return &t.base;
}

fn linkAt(t: *const model.Text, p: usize) ?[]const u8 {
    for (t.links.items) |*l| {
        if (p >= l.start and p < @as(usize, l.start) + l.len) return l.url.items;
    }
    return null;
}

fn nextBoundary(t: *const model.Text, p: usize, limit: usize) usize {
    var e = limit;
    for (t.runs.items) |r| {
        const s: usize = r.start;
        const f = s + r.len;
        if (s > p and s < e) e = s;
        if (f > p and f < e) e = f;
    }
    for (t.links.items) |l| {
        const s: usize = l.start;
        const f = s + l.len;
        if (s > p and s < e) e = s;
        if (f > p and f < e) e = f;
    }
    return e;
}

fn alignName(a: model.Align) []const u8 {
    return switch (a) {
        .left => "l",
        .center => "ctr",
        .right => "r",
        .justify => "just",
    };
}

fn bullet(b: *Buf, kind: model.ListKind) Err!void {
    switch (kind) {
        .none => {},
        .bullet => try b.raw("<a:buFont typeface=\"Arial\"/><a:buChar char=\"•\"/>"),
        .square => try b.raw("<a:buFont typeface=\"Arial\"/><a:buChar char=\"▪\"/>"),
        .check => try b.raw("<a:buFont typeface=\"Segoe UI Symbol\"/><a:buChar char=\"✓\"/>"),
        .number => try b.raw("<a:buFont typeface=\"+mj-lt\"/><a:buAutoNum type=\"arabicPeriod\"/>"),
        .letter => try b.raw("<a:buFont typeface=\"+mj-lt\"/><a:buAutoNum type=\"alphaUcPeriod\"/>"),
    }
}

fn face(b: *Buf, env: Env, style: *const model.RunStyle) Err!void {
    const name = if (style.font.len > 0) style.font.slice() else if (env.font.len > 0) env.font else "Arial";
    inline for (.{ "latin", "ea", "cs" }) |tag| {
        try b.raw("<a:" ++ tag ++ " typeface=\"");
        try b.esc(name);
        try b.raw("\"/>");
    }
}

fn run(b: *Buf, env: Env, style: *const model.RunStyle, url: ?[]const u8, text: []const u8) Err!void {
    try b.print("<a:r><a:rPr lang=\"es-ES\" sz=\"{d}\" b=\"{d}\" i=\"{d}\"", .{
        xml.sizeHundredths(style.size),
        @intFromBool(style.bold),
        @intFromBool(style.italic),
    });
    if (style.underline) try b.raw(" u=\"sng\"");
    if (style.strike) try b.raw(" strike=\"sngStrike\"");
    if (@abs(style.spacing) > 0.1) try b.print(" spc=\"{d}\"", .{xml.round(@as(f64, style.spacing) * 75)});
    try b.raw(" dirty=\"0\">");
    try xml.solidFill(b, style.color, env.opacity);
    try face(b, env, style);
    if (url) |u| {
        if (try env.rels.link(u)) |id| try b.print("<a:hlinkClick r:id=\"{s}\"/>", .{id});
    }
    try b.raw("</a:rPr><a:t xml:space=\"preserve\">");
    try b.esc(text);
    try b.raw("</a:t></a:r>");
}

fn paragraph(b: *Buf, t: *const model.Text, env: Env, ps: usize, pe: usize) Err!void {
    const text = t.str();
    const empty = pe <= ps;
    const first = styleAt(t, ps);
    try b.print("<a:p><a:pPr algn=\"{s}\"", .{alignName(t.@"align")});
    const listed = t.list != .none and !empty;
    if (listed) {
        const mar = xml.round(@as(f64, first.size) * 1.5 * env.scale);
        try b.print(" marL=\"{d}\" indent=\"-{d}\"", .{ mar, mar });
    }
    try b.raw(">");
    if (t.line_height >= 0.5 and t.line_height <= 5) {
        const pct = xml.round(@as(f64, t.line_height) / line_ratio * 100000);
        try b.print("<a:lnSpc><a:spcPct val=\"{d}\"/></a:lnSpc>", .{pct});
    }
    if (listed) try bullet(b, t.list) else if (t.list != .none) try b.raw("<a:buNone/>");
    try b.raw("</a:pPr>");
    if (empty) {
        try b.print("<a:endParaRPr lang=\"es-ES\" sz=\"{d}\" dirty=\"0\"/>", .{xml.sizeHundredths(first.size)});
    } else {
        var p = ps;
        while (p < pe) {
            const e = nextBoundary(t, p, pe);
            try run(b, env, styleAt(t, p), linkAt(t, p), text[p..e]);
            p = e;
        }
    }
    try b.raw("</a:p>");
}

pub fn paragraphs(b: *Buf, t: *const model.Text, env: Env) Err!void {
    const text = t.str();
    var start: usize = 0;
    while (true) {
        const nl = std.mem.indexOfScalarPos(u8, text, start, '\n');
        const end = nl orelse text.len;
        try paragraph(b, t, env, start, end);
        start = (nl orelse break) + 1;
    }
}

pub fn topInset(t: *const model.Text, env: Env) i64 {
    if (t.line_height >= line_ratio or t.line_height < 0.5) return 0;
    const text = t.str();
    const end = std.mem.indexOfScalar(u8, text, '\n') orelse text.len;
    var size: f32 = styleAt(t, 0).size;
    var p: usize = 0;
    while (p < end) {
        size = @max(size, styleAt(t, p).size);
        p = nextBoundary(t, p, end);
    }
    return xml.round(@as(f64, (line_ratio - t.line_height) / 2 * size) * env.scale);
}
