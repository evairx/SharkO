const std = @import("std");

pub const Entry = struct {
    name: []const u8,
    data: []const u8,
    method: u16,
};

fn rd16(b: []const u8, o: usize) u16 {
    return std.mem.readInt(u16, b[o..][0..2], .little);
}

fn rd32(b: []const u8, o: usize) u32 {
    return std.mem.readInt(u32, b[o..][0..4], .little);
}

pub fn readZip(a: std.mem.Allocator, bytes: []const u8) ![]Entry {
    if (bytes.len < 22) return error.BadZip;
    const eocd = bytes.len - 22;
    if (rd32(bytes, eocd) != 0x06054b50) return error.BadZip;
    const count = rd16(bytes, eocd + 10);
    var cd: usize = rd32(bytes, eocd + 16);
    if (rd32(bytes, eocd + 12) + cd + 22 != bytes.len) return error.BadZip;
    const out = try a.alloc(Entry, count);
    for (out) |*e| {
        if (rd32(bytes, cd) != 0x02014b50) return error.BadZip;
        const method = rd16(bytes, cd + 10);
        const crc = rd32(bytes, cd + 16);
        const csize = rd32(bytes, cd + 20);
        const usize_ = rd32(bytes, cd + 24);
        const nlen = rd16(bytes, cd + 28);
        const elen = rd16(bytes, cd + 30);
        const clen = rd16(bytes, cd + 32);
        const lo = rd32(bytes, cd + 42);
        const name = bytes[cd + 46 ..][0..nlen];
        cd += 46 + nlen + elen + clen;
        if (rd32(bytes, lo) != 0x04034b50) return error.BadZip;
        if (rd32(bytes, lo + 14) != crc or rd32(bytes, lo + 18) != csize or rd32(bytes, lo + 22) != usize_) return error.BadZip;
        const lname = rd16(bytes, lo + 26);
        const lextra = rd16(bytes, lo + 28);
        const payload = bytes[lo + 30 + lname + lextra ..][0..csize];
        var data: []const u8 = payload;
        if (method == 8) {
            var list: std.ArrayListUnmanaged(u8) = .{};
            var fbs = std.io.fixedBufferStream(payload);
            try std.compress.flate.decompress(fbs.reader(), list.writer(a));
            data = list.items;
        } else if (method != 0) return error.BadZip;
        if (data.len != usize_) return error.BadZip;
        if (std.hash.Crc32.hash(data) != crc) return error.BadCrc;
        e.* = .{ .name = name, .data = data, .method = method };
    }
    return out;
}

fn validEntity(s: []const u8) bool {
    const end = std.mem.indexOfScalar(u8, s, ';') orelse return false;
    const body = s[1..end];
    const names = [_][]const u8{ "amp", "lt", "gt", "quot", "apos" };
    for (names) |n| if (std.mem.eql(u8, body, n)) return true;
    if (body.len > 1 and body[0] == '#') {
        if (body[1] == 'x') return body.len > 2;
        for (body[1..]) |c| if (!std.ascii.isDigit(c)) return false;
        return true;
    }
    return false;
}

fn checkText(s: []const u8) !void {
    for (s, 0..) |c, i| {
        if (c == '&' and !validEntity(s[i..])) return error.BadEntity;
        if (c < 0x20 and c != 0x09 and c != 0x0A and c != 0x0D) return error.BadControl;
    }
}

pub fn checkXml(src: []const u8) !void {
    var stack: [256][]const u8 = undefined;
    var depth: usize = 0;
    var roots: usize = 0;
    var i: usize = 0;
    while (i < src.len) {
        if (src[i] != '<') {
            const next = std.mem.indexOfScalarPos(u8, src, i, '<') orelse src.len;
            try checkText(src[i..next]);
            if (depth == 0 and std.mem.trim(u8, src[i..next], " \r\n\t").len > 0) return error.TextOutsideRoot;
            i = next;
            continue;
        }
        if (std.mem.startsWith(u8, src[i..], "<?")) {
            const e = std.mem.indexOfPos(u8, src, i, "?>") orelse return error.Unterminated;
            i = e + 2;
            continue;
        }
        if (std.mem.startsWith(u8, src[i..], "</")) {
            const e = std.mem.indexOfScalarPos(u8, src, i, '>') orelse return error.Unterminated;
            const name = std.mem.trim(u8, src[i + 2 .. e], " ");
            if (depth == 0 or !std.mem.eql(u8, stack[depth - 1], name)) return error.Mismatch;
            depth -= 1;
            i = e + 1;
            continue;
        }
        var j = i + 1;
        while (j < src.len and !std.ascii.isWhitespace(src[j]) and src[j] != '/' and src[j] != '>') j += 1;
        const name = src[i + 1 .. j];
        if (name.len == 0) return error.EmptyName;
        var seen: [32][]const u8 = undefined;
        var nseen: usize = 0;
        var self_close = false;
        while (true) {
            while (j < src.len and std.ascii.isWhitespace(src[j])) j += 1;
            if (j >= src.len) return error.Unterminated;
            if (src[j] == '>') {
                j += 1;
                break;
            }
            if (src[j] == '/') {
                if (j + 1 >= src.len or src[j + 1] != '>') return error.BadTag;
                self_close = true;
                j += 2;
                break;
            }
            const ns = j;
            while (j < src.len and src[j] != '=' and !std.ascii.isWhitespace(src[j]) and src[j] != '>') j += 1;
            const an = src[ns..j];
            if (an.len == 0 or j >= src.len or src[j] != '=') return error.BadAttr;
            if (j + 1 >= src.len or src[j + 1] != '"') return error.UnquotedAttr;
            const ve = std.mem.indexOfScalarPos(u8, src, j + 2, '"') orelse return error.Unterminated;
            const val = src[j + 2 .. ve];
            if (std.mem.indexOfScalar(u8, val, '<') != null) return error.BadAttrValue;
            try checkText(val);
            for (seen[0..nseen]) |p| if (std.mem.eql(u8, p, an)) return error.DuplicateAttr;
            if (nseen < seen.len) {
                seen[nseen] = an;
                nseen += 1;
            }
            j = ve + 1;
        }
        if (depth == 0) roots += 1;
        if (!self_close) {
            if (depth >= stack.len) return error.TooDeep;
            stack[depth] = name;
            depth += 1;
        }
        i = j;
    }
    if (depth != 0 or roots != 1) return error.Unbalanced;
}

pub fn attr(tag: []const u8, name: []const u8) ?[]const u8 {
    var buf: [64]u8 = undefined;
    const key = std.fmt.bufPrint(&buf, " {s}=\"", .{name}) catch return null;
    const s = std.mem.indexOf(u8, tag, key) orelse return null;
    const from = s + key.len;
    const e = std.mem.indexOfScalarPos(u8, tag, from, '"') orelse return null;
    return tag[from..e];
}

pub fn find(entries: []const Entry, name: []const u8) ?*const Entry {
    for (entries) |*e| if (std.mem.eql(u8, e.name, name)) return e;
    return null;
}

fn dirOf(path: []const u8) []const u8 {
    const i = std.mem.lastIndexOfScalar(u8, path, '/') orelse return "";
    return path[0..i];
}

fn resolve(a: std.mem.Allocator, base: []const u8, target: []const u8) ![]const u8 {
    var parts: std.ArrayListUnmanaged([]const u8) = .{};
    if (target.len > 0 and target[0] == '/') {
        var it = std.mem.splitScalar(u8, target[1..], '/');
        while (it.next()) |p| try parts.append(a, p);
    } else {
        var it = std.mem.splitScalar(u8, base, '/');
        while (it.next()) |p| if (p.len > 0) try parts.append(a, p);
        var it2 = std.mem.splitScalar(u8, target, '/');
        while (it2.next()) |p| {
            if (std.mem.eql(u8, p, "..")) {
                if (parts.items.len == 0) return error.BadTarget;
                _ = parts.pop();
            } else if (!std.mem.eql(u8, p, ".")) try parts.append(a, p);
        }
    }
    return std.mem.join(a, "/", parts.items);
}

fn relsOf(a: std.mem.Allocator, name: []const u8) ![]const u8 {
    const slash = std.mem.lastIndexOfScalar(u8, name, '/');
    const dir = if (slash) |s| name[0 .. s + 1] else "";
    const file = if (slash) |s| name[s + 1 ..] else name;
    return std.fmt.allocPrint(a, "{s}_rels/{s}.rels", .{ dir, file });
}

fn hasId(rels: []const u8, id: []const u8) bool {
    var from: usize = 0;
    while (std.mem.indexOfPos(u8, rels, from, "<Relationship ")) |s| {
        const e = std.mem.indexOfScalarPos(u8, rels, s, '>') orelse return false;
        if (attr(rels[s..e], "Id")) |v| if (std.mem.eql(u8, v, id)) return true;
        from = e;
    }
    return false;
}

fn checkRefs(xml_data: []const u8, rels: []const u8) !void {
    inline for (.{ " r:id=\"", " r:embed=\"" }) |key| {
        var from: usize = 0;
        while (std.mem.indexOfPos(u8, xml_data, from, key)) |s| {
            const vs = s + key.len;
            const ve = std.mem.indexOfScalarPos(u8, xml_data, vs, '"') orelse return error.Unterminated;
            if (!hasId(rels, xml_data[vs..ve])) return error.MissingRelationship;
            from = ve;
        }
    }
}

fn checkIds(data: []const u8) !void {
    var seen = std.StaticBitSet(4096).initEmpty();
    var from: usize = 0;
    while (std.mem.indexOfPos(u8, data, from, "<p:cNvPr ")) |s| {
        const e = std.mem.indexOfScalarPos(u8, data, s, '>') orelse return error.Unterminated;
        const id = try std.fmt.parseInt(usize, attr(data[s..e], "id") orelse return error.NoId, 10);
        if (id >= 4096 or seen.isSet(id)) return error.DuplicateShapeId;
        seen.set(id);
        from = e;
    }
}

pub fn checkPackage(a: std.mem.Allocator, entries: []const Entry) !void {
    if (entries.len == 0 or !std.mem.eql(u8, entries[0].name, "[Content_Types].xml")) return error.ContentTypesNotFirst;
    const ct = entries[0].data;
    for (entries, 0..) |e, i| {
        for (entries[0..i]) |p| if (std.mem.eql(u8, p.name, e.name)) return error.DuplicateEntry;
        const is_xml = std.mem.endsWith(u8, e.name, ".xml") or std.mem.endsWith(u8, e.name, ".rels");
        if (is_xml) try checkXml(e.data);
        if (i == 0) continue;
        const dot = std.mem.lastIndexOfScalar(u8, e.name, '.') orelse return error.NoExtension;
        const ext = e.name[dot + 1 ..];
        const part = try std.fmt.allocPrint(a, " PartName=\"/{s}\"", .{e.name});
        const def = try std.fmt.allocPrint(a, "<Default Extension=\"{s}\"", .{ext});
        if (std.mem.indexOf(u8, ct, part) == null and std.mem.indexOf(u8, ct, def) == null) return error.NoContentType;
    }
    for (entries) |e| {
        if (std.mem.endsWith(u8, e.name, ".rels")) {
            const src_dir = if (std.mem.endsWith(u8, dirOf(e.name), "_rels")) dirOf(dirOf(e.name)) else "";
            var from: usize = 0;
            while (std.mem.indexOfPos(u8, e.data, from, "<Relationship ")) |s| {
                const end = std.mem.indexOfScalarPos(u8, e.data, s, '>') orelse return error.Unterminated;
                const tag = e.data[s..end];
                from = end;
                if (attr(tag, "TargetMode")) |m| if (std.mem.eql(u8, m, "External")) continue;
                const target = attr(tag, "Target") orelse return error.NoTarget;
                const path = try resolve(a, src_dir, target);
                if (find(entries, path) == null) return error.DanglingTarget;
            }
        } else if (std.mem.endsWith(u8, e.name, ".xml") and !std.mem.startsWith(u8, e.name, "[")) {
            const rn = try relsOf(a, e.name);
            if (find(entries, rn)) |r| try checkRefs(e.data, r.data) else if (std.mem.indexOf(u8, e.data, " r:id=\"") != null) return error.MissingRelationship;
            if (std.mem.startsWith(u8, e.name, "ppt/slides/")) try checkIds(e.data);
        }
    }
}
