const std = @import("std");
const model = @import("../model.zig");
const types = @import("types.zig");
const chars = @import("chars.zig");

const A = std.mem.Allocator;
const Text = model.Text;
const RunStyle = model.RunStyle;
const Run = model.Run;
const Link = model.Link;
const StyleChange = types.StyleChange;
const StyleSummary = types.StyleSummary;

fn runAt(t: *const Text, pos: u32) ?usize {
    for (t.runs.items, 0..) |r, i| if (pos >= r.start and pos < r.start + r.len) return i;
    return null;
}

pub fn styleAt(t: *const Text, at: u32) RunStyle {
    if (t.text.items.len == 0 or t.runs.items.len == 0) return t.base;
    if (at == 0) return t.runs.items[0].style;
    if (runAt(t, at - 1)) |i| return t.runs.items[i].style;
    return t.runs.items[t.runs.items.len - 1].style;
}

fn normalizeRuns(a: A, t: *Text, n: u32) void {
    var w: usize = 0;
    var pos: u32 = 0;
    for (0..t.runs.items.len) |i| {
        const r = t.runs.items[i];
        if (r.len == 0 or pos >= n) continue;
        const len = @min(r.len, n - pos);
        if (w > 0 and t.runs.items[w - 1].style.same(&r.style)) {
            t.runs.items[w - 1].len += len;
        } else {
            t.runs.items[w] = .{ .start = pos, .len = len, .style = r.style };
            w += 1;
        }
        pos += len;
    }
    t.runs.items.len = w;
    if (pos >= n) return;
    if (w > 0) {
        t.runs.items[w - 1].len += n - pos;
    } else {
        t.runs.append(a, .{ .start = 0, .len = n, .style = t.base }) catch {};
    }
}

fn linkLess(_: void, x: Link, y: Link) bool {
    return x.start < y.start;
}

fn normalizeLinks(a: A, t: *Text, n: u32) void {
    std.sort.insertion(Link, t.links.items, {}, linkLess);
    var w: usize = 0;
    var prev_end: u32 = 0;
    for (0..t.links.items.len) |i| {
        var l = t.links.items[i];
        var s = chars.snapBack(t.text.items, @min(l.start, n));
        const e = chars.snapForward(t.text.items, @min(l.start +| l.len, n));
        if (s < prev_end) s = prev_end;
        if (e <= s) {
            l.url.deinit(a);
            continue;
        }
        l.start = s;
        l.len = e - s;
        prev_end = e;
        t.links.items[w] = l;
        w += 1;
    }
    t.links.items.len = w;
}

pub fn normalize(a: A, t: *Text) void {
    const n: u32 = @intCast(t.text.items.len);
    if (n == 0) {
        t.runs.clearRetainingCapacity();
        for (t.links.items) |*l| l.url.deinit(a);
        t.links.clearRetainingCapacity();
        return;
    }
    normalizeRuns(a, t, n);
    normalizeLinks(a, t, n);
}

fn splitRun(a: A, t: *Text, pos: u32) !void {
    for (t.runs.items, 0..) |*r, i| {
        if (pos > r.start and pos < r.start + r.len) {
            const tail: Run = .{ .start = pos, .len = r.start + r.len - pos, .style = r.style };
            r.len = pos - r.start;
            try t.runs.insert(a, i + 1, tail);
            return;
        }
    }
}

pub fn insertText(a: A, t: *Text, at_in: u32, bytes: []const u8, style: ?RunStyle) !void {
    var n: usize = 0;
    for (bytes) |c| {
        if (c != '\r') n += 1;
    }
    if (n == 0) return;
    const was_empty = t.text.items.len == 0;
    const at = chars.snapBack(t.text.items, at_in);
    const s = style orelse styleAt(t, at);
    try t.text.ensureUnusedCapacity(a, n);
    try t.runs.ensureUnusedCapacity(a, 3);
    const old_len = t.text.items.len;
    t.text.items.len = old_len + n;
    const items = t.text.items;
    std.mem.copyBackwards(u8, items[at + n .. old_len + n], items[at..old_len]);
    var w: usize = at;
    for (bytes) |c| {
        if (c != '\r') {
            items[w] = c;
            w += 1;
        }
    }
    const nn: u32 = @intCast(n);
    if (was_empty) {
        t.base = s;
        t.runs.clearRetainingCapacity();
        t.runs.appendAssumeCapacity(.{ .start = 0, .len = nn, .style = s });
        return;
    }
    try splitRun(a, t, at);
    var idx: usize = t.runs.items.len;
    for (t.runs.items, 0..) |*r, i| {
        if (r.start >= at) {
            idx = @min(idx, i);
            r.start += nn;
        }
    }
    t.runs.insertAssumeCapacity(idx, .{ .start = at, .len = nn, .style = s });
    for (t.links.items) |*l| {
        if (at <= l.start) {
            l.start += nn;
        } else if (at < l.start + l.len) {
            l.len += nn;
        }
    }
    normalize(a, t);
}

pub fn deleteText(a: A, t: *Text, start_in: u32, end_in: u32) !void {
    const len: u32 = @intCast(t.text.items.len);
    const start = chars.snapBack(t.text.items, @min(start_in, len));
    const end = chars.snapForward(t.text.items, @min(end_in, len));
    if (start >= end) return;
    const d = end - start;
    const first_style = if (runAt(t, start)) |i| t.runs.items[i].style else t.base;
    var w: usize = 0;
    var pos: u32 = 0;
    for (0..t.runs.items.len) |i| {
        const r = t.runs.items[i];
        const ov_s = @max(r.start, start);
        const ov_e = @min(r.start + r.len, end);
        const ov = if (ov_e > ov_s) ov_e - ov_s else 0;
        const nl = r.len - ov;
        if (nl == 0) continue;
        t.runs.items[w] = .{ .start = pos, .len = nl, .style = r.style };
        pos += nl;
        w += 1;
    }
    t.runs.items.len = w;
    for (t.links.items) |*l| {
        const ls = l.start;
        const le = l.start + l.len;
        const ns = if (ls <= start) ls else if (ls >= end) ls - d else start;
        const ne = if (le <= start) le else if (le >= end) le - d else start;
        l.start = ns;
        l.len = ne - ns;
    }
    std.mem.copyForwards(u8, t.text.items[start..], t.text.items[end..]);
    t.text.items.len -= d;
    if (t.text.items.len == 0) t.base = first_style;
    normalize(a, t);
}

fn setField(s: *RunStyle, change: StyleChange) void {
    switch (change) {
        .font => |v| s.font = v,
        .size => |v| s.size = v,
        .bold => |v| s.bold = v,
        .italic => |v| s.italic = v,
        .underline => |v| s.underline = v,
        .strike => |v| s.strike = v,
        .color => |v| s.color = v,
        .spacing => |v| s.spacing = v,
    }
}

pub fn applyStyle(a: A, t: *Text, start_in: u32, end_in: u32, change: StyleChange) !void {
    const len: u32 = @intCast(t.text.items.len);
    if (len == 0) {
        setField(&t.base, change);
        return;
    }
    const start = chars.snapBack(t.text.items, @min(start_in, len));
    const end = chars.snapForward(t.text.items, @min(end_in, len));
    if (start >= end) return;
    try splitRun(a, t, start);
    try splitRun(a, t, end);
    for (t.runs.items) |*r| {
        if (r.start >= start and r.start + r.len <= end) setField(&r.style, change);
    }
    normalize(a, t);
}

fn fromStyle(s: RunStyle) StyleSummary {
    return .{
        .font = s.font,
        .size = s.size,
        .bold = s.bold,
        .italic = s.italic,
        .underline = s.underline,
        .strike = s.strike,
        .color = s.color,
        .spacing = s.spacing,
    };
}

fn sameValue(x: anytype, y: anytype) bool {
    if (@TypeOf(x) == model.FontName) return x.eql(&y);
    return x == y;
}

pub fn mergeSummary(acc: ?StyleSummary, s: StyleSummary) StyleSummary {
    var out = acc orelse return s;
    inline for (@typeInfo(StyleSummary).@"struct".fields) |f| {
        if (@field(out, f.name)) |v| {
            if (@field(s, f.name)) |o| {
                if (!sameValue(v, o)) @field(out, f.name) = null;
            } else @field(out, f.name) = null;
        }
    }
    return out;
}

pub fn summary(t: *const Text, start: u32, end: u32) StyleSummary {
    const n: u32 = @intCast(t.text.items.len);
    if (n == 0 or t.runs.items.len == 0) return fromStyle(t.base);
    const s = @min(start, n);
    const e = @min(end, n);
    if (e <= s) return fromStyle(styleAt(t, s));
    var out: ?StyleSummary = null;
    for (t.runs.items) |r| {
        if (r.start + r.len <= s or r.start >= e) continue;
        out = mergeSummary(out, fromStyle(r.style));
    }
    return out orelse fromStyle(t.base);
}

pub fn setPlain(a: A, t: *Text, bytes: []const u8, style: RunStyle) !void {
    var n: usize = 0;
    for (bytes) |c| {
        if (c != '\r') n += 1;
    }
    try t.text.ensureTotalCapacity(a, n);
    try t.runs.ensureTotalCapacity(a, 1);
    t.text.clearRetainingCapacity();
    t.runs.clearRetainingCapacity();
    for (t.links.items) |*l| l.url.deinit(a);
    t.links.clearRetainingCapacity();
    t.base = style;
    for (bytes) |c| {
        if (c != '\r') t.text.appendAssumeCapacity(c);
    }
    if (n > 0) t.runs.appendAssumeCapacity(.{ .start = 0, .len = @intCast(n), .style = style });
}

fn freeLinks(a: A, list: []Link) void {
    for (list) |*l| l.url.deinit(a);
}

pub fn setLink(a: A, t: *Text, start_in: u32, end_in: u32, url: []const u8) !void {
    const len: u32 = @intCast(t.text.items.len);
    const start = chars.snapBack(t.text.items, @min(start_in, len));
    const end = chars.snapForward(t.text.items, @min(end_in, len));
    if (start >= end) return;
    var out: std.ArrayListUnmanaged(Link) = .{};
    errdefer {
        freeLinks(a, out.items);
        out.deinit(a);
    }
    try out.ensureTotalCapacity(a, t.links.items.len * 2 + 1);
    for (t.links.items) |l| {
        const ls = l.start;
        const le = l.start + l.len;
        if (le <= start or ls >= end) {
            var c: Link = .{ .start = ls, .len = l.len };
            try c.url.appendSlice(a, l.url.items);
            out.appendAssumeCapacity(c);
            continue;
        }
        if (ls < start) {
            var c: Link = .{ .start = ls, .len = start - ls };
            try c.url.appendSlice(a, l.url.items);
            out.appendAssumeCapacity(c);
        }
        if (le > end) {
            var c: Link = .{ .start = end, .len = le - end };
            try c.url.appendSlice(a, l.url.items);
            out.appendAssumeCapacity(c);
        }
    }
    if (url.len > 0) {
        var c: Link = .{ .start = start, .len = end - start };
        try c.url.appendSlice(a, url);
        out.appendAssumeCapacity(c);
    }
    freeLinks(a, t.links.items);
    t.links.deinit(a);
    t.links = out;
    normalize(a, t);
}

pub fn linkAt(t: *const Text, at: u32) ?[]const u8 {
    for (t.links.items) |l| {
        if (at >= l.start and at < l.start + l.len) return l.url.items;
    }
    return null;
}
