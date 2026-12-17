const std = @import("std");
const motor = @import("motor");
const model = @import("model.zig");
const state_mod = @import("state.zig");
const ui = motor.ui;
const Pos = model.Pos;
const DocState = state_mod.DocState;

pub const max_query: usize = 256;
pub const max_matches: usize = 20_000;

pub const Find = struct {
    a: std.mem.Allocator = undefined,
    query: std.ArrayListUnmanaged(u8) = .{},
    replacement: std.ArrayListUnmanaged(u8) = .{},
    matches: std.ArrayListUnmanaged([2]Pos) = .{},
    current: ?usize = null,
    version: u64 = 0,
    case_sensitive: bool = false,
    open: ui.Store(bool) = undefined,
    count_label: ui.Store([]const u8) = undefined,
    tip_shown: ui.Store(bool) = undefined,
    tip_label: ui.Store([]const u8) = undefined,
    label_buf: [2][32]u8 = undefined,
    label_flip: u1 = 0,
    query_input: ?*ui.Element = null,
    replace_input: ?*ui.Element = null,
    inited: bool = false,

    pub fn init(self: *Find, a: std.mem.Allocator) void {
        self.a = a;
        self.open = ui.stores(bool, a, false);
        self.count_label = ui.stores([]const u8, a, "");
        self.tip_shown = ui.stores(bool, a, false);
        self.tip_label = ui.stores([]const u8, a, "");
        self.inited = true;
    }

    pub fn deinit(self: *Find) void {
        if (!self.inited) return;
        self.query.deinit(self.a);
        self.replacement.deinit(self.a);
        self.matches.deinit(self.a);
        self.open.deinit();
        self.count_label.deinit();
        self.tip_shown.deinit();
        self.tip_label.deinit();
        self.inited = false;
    }

    pub fn isOpen(self: *Find) bool {
        return self.inited and self.open.get();
    }

    pub fn setQuery(self: *Find, text: []const u8) void {
        self.query.clearRetainingCapacity();
        self.query.appendSlice(self.a, text[0..@min(text.len, max_query)]) catch {};
        self.version = 0;
    }

    pub fn setReplacement(self: *Find, text: []const u8) void {
        self.replacement.clearRetainingCapacity();
        self.replacement.appendSlice(self.a, text[0..@min(text.len, max_query)]) catch {};
    }

    pub fn currentMatch(self: *Find) ?[2]Pos {
        const i = self.current orelse return null;
        if (i >= self.matches.items.len) return null;
        return self.matches.items[i];
    }

    pub fn showReplaced(self: *Find, n: usize) void {
        if (!self.inited) return;
        self.label_flip +%= 1;
        const buf = &self.label_buf[self.label_flip];
        const text = std.fmt.bufPrint(buf, "{d} {s}", .{ n, if (n == 1) "cambio" else "cambios" }) catch "";
        self.count_label.set(text);
    }

    fn updateLabel(self: *Find) void {
        if (!self.inited) return;
        if (self.query.items.len == 0) return self.count_label.set("");
        if (self.matches.items.len == 0) return self.count_label.set("Sin resultados");
        self.label_flip +%= 1;
        const buf = &self.label_buf[self.label_flip];
        const cur = (self.current orelse 0) + 1;
        const text = std.fmt.bufPrint(buf, "{d} de {d}", .{ cur, self.matches.items.len }) catch "";
        self.count_label.set(text);
    }
};

fn foldByte(prev: u8, c: u8) u8 {
    if (c >= 'A' and c <= 'Z') return c + 32;
    if (prev == 0xC3 and c >= 0x80 and c <= 0x9E and c != 0x97) return c + 0x20;
    return c;
}

fn matchAt(text: []const u8, i: usize, q: []const u8, case_sensitive: bool) bool {
    if (i + q.len > text.len) return false;
    if (i + q.len < text.len and model.isCont(text[i + q.len])) return false;
    for (q, 0..) |qc, j| {
        const tc = text[i + j];
        if (case_sensitive) {
            if (tc != qc) return false;
            continue;
        }
        const tp: u8 = if (j > 0) text[i + j - 1] else 0;
        const qp: u8 = if (j > 0) q[j - 1] else 0;
        if (foldByte(tp, tc) != foldByte(qp, qc)) return false;
    }
    return true;
}

fn usableQuery(q: []const u8) bool {
    if (q.len == 0) return false;
    for (q) |c| {
        if (c == '\n' or c == '\r' or c == model.image_char) return false;
    }
    return !model.isCont(q[0]);
}

pub fn collect(a: std.mem.Allocator, doc: *model.Doc, query: []const u8, case_sensitive: bool, out: *std.ArrayListUnmanaged([2]Pos)) !void {
    out.clearRetainingCapacity();
    if (!usableQuery(query)) return;
    for (doc.blocks.items, 0..) |*b, bi| {
        const t = b.text.items;
        var i: usize = 0;
        while (i + query.len <= t.len) {
            if (!model.isCont(t[i]) and matchAt(t, i, query, case_sensitive)) {
                try out.append(a, .{ .{ .block = bi, .off = i }, .{ .block = bi, .off = i + query.len } });
                if (out.items.len >= max_matches) return;
                i += query.len;
            } else {
                i += 1;
            }
        }
    }
}

fn firstAttr(doc: *model.Doc, p: Pos) model.Attr {
    const b = doc.block(p.block);
    var i = p.off;
    while (i < b.len()) : (i += 1) {
        if (!model.isCont(b.text.items[i]) and b.text.items[i] != model.image_char) {
            var at = b.attrs.items[i];
            at.img = 0;
            return at;
        }
    }
    var at = doc.attrAt(p);
    at.img = 0;
    return at;
}

pub fn replaceRange(doc: *model.Doc, m: [2]Pos, replacement: []const u8) !Pos {
    const attr = firstAttr(doc, m[0]);
    const p = try doc.remove(m[0], m[1]);
    return doc.insertPlain(p, replacement, attr);
}

pub fn replaceRanges(doc: *model.Doc, ranges: []const [2]Pos, replacement: []const u8) !void {
    var i = ranges.len;
    while (i > 0) {
        i -= 1;
        _ = try replaceRange(doc, ranges[i], replacement);
    }
}

fn nearestFrom(f: *Find, from: Pos) ?usize {
    if (f.matches.items.len == 0) return null;
    for (f.matches.items, 0..) |m, i| {
        if (!m[0].less(from)) return i;
    }
    return 0;
}

fn lastBefore(f: *Find, from: Pos) ?usize {
    const n = f.matches.items.len;
    if (n == 0) return null;
    var i = n;
    while (i > 0) {
        i -= 1;
        if (f.matches.items[i][0].less(from)) return i;
    }
    return n - 1;
}

pub fn search(s: *DocState) void {
    const f = &s.find;
    collect(f.a, &s.doc, f.query.items, f.case_sensitive, &f.matches) catch {};
    f.version = s.doc.version;
    f.current = nearestFrom(f, s.sel()[0]);
    f.updateLabel();
}

pub fn refresh(s: *DocState) void {
    const f = &s.find;
    if (!f.isOpen()) return;
    if (f.version == s.doc.version) return;
    search(s);
}

pub fn select(s: *DocState, i: usize) void {
    const f = &s.find;
    if (i >= f.matches.items.len) return;
    f.current = i;
    const m = f.matches.items[i];
    s.moveTo(m[0], false);
    s.moveTo(m[1], true);
    s.goal_x = null;
    s.syncToolbar();
    f.updateLabel();
}

fn selectedIndex(s: *DocState) ?usize {
    const f = &s.find;
    const m = f.currentMatch() orelse return null;
    const r = s.sel();
    if (r[0].eql(m[0]) and r[1].eql(m[1])) return f.current;
    return null;
}

pub fn next(s: *DocState, forward: bool) void {
    const f = &s.find;
    if (f.version != s.doc.version) search(s);
    const n = f.matches.items.len;
    if (n == 0) return;
    const i = if (selectedIndex(s)) |cur|
        (if (forward) (cur + 1) % n else (cur + n - 1) % n)
    else if (forward)
        nearestFrom(f, s.sel()[0]).?
    else
        lastBefore(f, s.sel()[0]).?;
    select(s, i);
}

pub fn setQuery(s: *DocState, text: []const u8) void {
    const f = &s.find;
    f.setQuery(text);
    search(s);
    if (f.current) |i| select(s, i);
}

pub fn replaceOne(s: *DocState) void {
    const f = &s.find;
    if (f.version != s.doc.version) search(s);
    const m = f.currentMatch() orelse return;
    s.record(.other);
    const p = replaceRange(&s.doc, m, f.replacement.items) catch return;
    s.moveTo(s.doc.clamp(p), false);
    search(s);
    if (f.current) |i| select(s, i) else s.syncToolbar();
}

pub fn replaceAll(s: *DocState) usize {
    const f = &s.find;
    if (f.version != s.doc.version) search(s);
    const n = f.matches.items.len;
    if (n == 0) return 0;
    const first = f.matches.items[0][0];
    s.record(.other);
    replaceRanges(&s.doc, f.matches.items, f.replacement.items) catch {};
    s.moveTo(s.doc.clamp(first), false);
    s.syncToolbar();
    search(s);
    f.showReplaced(n);
    return n;
}

pub fn clear(s: *DocState) void {
    const f = &s.find;
    f.matches.clearRetainingCapacity();
    f.current = null;
    f.version = 0;
}

test "collect folds case and accents" {
    const a = std.testing.allocator;
    var d = try model.Doc.init(a);
    defer d.deinit();
    _ = try d.insertPlain(.{}, "Hola ÁRBOL y árbol\nhola hola", .{});
    var out: std.ArrayListUnmanaged([2]Pos) = .{};
    defer out.deinit(a);
    try collect(a, &d, "árbol", false, &out);
    try std.testing.expectEqual(@as(usize, 2), out.items.len);
    try collect(a, &d, "árbol", true, &out);
    try std.testing.expectEqual(@as(usize, 1), out.items.len);
    try collect(a, &d, "HOLA", false, &out);
    try std.testing.expectEqual(@as(usize, 3), out.items.len);
    try std.testing.expectEqual(@as(usize, 1), out.items[2][0].block);
    try std.testing.expectEqual(@as(usize, 5), out.items[2][0].off);
    try collect(a, &d, "hola\nhola", false, &out);
    try std.testing.expectEqual(@as(usize, 0), out.items.len);
    try collect(a, &d, "aa", false, &out);
    try std.testing.expectEqual(@as(usize, 0), out.items.len);
}

test "replace ranges keeps attrs" {
    const a = std.testing.allocator;
    var d = try model.Doc.init(a);
    defer d.deinit();
    _ = try d.insertPlain(.{}, "gato y gato\notro gato", .{});
    d.applyChange(.{ .block = 0, .off = 7 }, .{ .block = 0, .off = 11 }, .{ .bold = true });
    var out: std.ArrayListUnmanaged([2]Pos) = .{};
    defer out.deinit(a);
    try collect(a, &d, "gato", false, &out);
    try std.testing.expectEqual(@as(usize, 3), out.items.len);
    try replaceRanges(&d, out.items, "perro");
    try std.testing.expectEqualStrings("perro y perro", d.block(0).text.items);
    try std.testing.expectEqualStrings("otro perro", d.block(1).text.items);
    try std.testing.expect(d.block(0).attrs.items[8].weight == .bold);
    try std.testing.expect(d.block(0).attrs.items[0].weight == .regular);
    try std.testing.expectEqual(d.block(0).text.items.len, d.block(0).attrs.items.len);
    try collect(a, &d, "gato", false, &out);
    try std.testing.expectEqual(@as(usize, 0), out.items.len);
}
