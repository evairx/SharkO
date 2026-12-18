const std = @import("std");
const font = @import("../../deck/pptx/font.zig");

fn readFont(a: std.mem.Allocator, name: []const u8) ![]u8 {
    var buf: [128]u8 = undefined;
    const path = try std.fmt.bufPrint(&buf, "C:\\Windows\\Fonts\\{s}", .{name});
    const f = std.fs.openFileAbsolute(path, .{}) catch return error.SkipZigTest;
    defer f.close();
    return f.readToEndAlloc(a, 64 * 1024 * 1024) catch return error.SkipZigTest;
}

fn w16(l: *std.ArrayList(u8), v: u16) !void {
    var b: [2]u8 = undefined;
    std.mem.writeInt(u16, &b, v, .big);
    try l.appendSlice(&b);
}

fn w32(l: *std.ArrayList(u8), v: u32) !void {
    var b: [4]u8 = undefined;
    std.mem.writeInt(u32, &b, v, .big);
    try l.appendSlice(&b);
}

const Synth = struct {
    fs_type: u16 = 0,
    weight: u16 = 400,
    sel: u16 = 0,
    family_utf16: []const u16 = &[_]u16{ 'D', 'e', 'm', 'o' },
};

fn synthFont(a: std.mem.Allocator, o: Synth) ![]u8 {
    var head = std.ArrayList(u8).init(a);
    defer head.deinit();
    try head.appendNTimes(0, 8);
    try w32(&head, 0xAABBCCDD);
    try head.appendNTimes(0, 32);
    try w16(&head, 0);

    var os2 = std.ArrayList(u8).init(a);
    defer os2.deinit();
    try w16(&os2, 1);
    try w16(&os2, 0);
    try w16(&os2, o.weight);
    try w16(&os2, 5);
    try w16(&os2, o.fs_type);
    try os2.appendNTimes(0, 22);
    try os2.appendSlice(&[_]u8{ 2, 11, 6, 4, 2, 2, 2, 2, 2, 4 });
    try w32(&os2, 1);
    try w32(&os2, 2);
    try w32(&os2, 3);
    try w32(&os2, 4);
    try os2.appendNTimes(0, 4);
    try w16(&os2, o.sel);
    try os2.appendNTimes(0, 14);
    try w32(&os2, 1);
    try w32(&os2, 0);

    var name = std.ArrayList(u8).init(a);
    defer name.deinit();
    try w16(&name, 0);
    try w16(&name, 1);
    try w16(&name, 18);
    try w16(&name, 3);
    try w16(&name, 1);
    try w16(&name, 0x409);
    try w16(&name, 1);
    try w16(&name, @intCast(o.family_utf16.len * 2));
    try w16(&name, 0);
    for (o.family_utf16) |u| try w16(&name, u);

    const tables = [_]struct { tag: *const [4]u8, data: []const u8 }{
        .{ .tag = "OS/2", .data = os2.items },
        .{ .tag = "head", .data = head.items },
        .{ .tag = "name", .data = name.items },
    };
    var out = std.ArrayList(u8).init(a);
    errdefer out.deinit();
    try w32(&out, 0x00010000);
    try w16(&out, tables.len);
    try out.appendNTimes(0, 6);
    var off: u32 = 12 + tables.len * 16;
    for (tables) |t| {
        try out.appendSlice(t.tag);
        try w32(&out, 0);
        try w32(&out, off);
        try w32(&out, @intCast(t.data.len));
        off += @intCast(t.data.len);
    }
    for (tables) |t| try out.appendSlice(t.data);
    return out.toOwnedSlice();
}

test "embeddable follows fsType bits" {
    try std.testing.expect(font.embeddable(0));
    try std.testing.expect(font.embeddable(4));
    try std.testing.expect(font.embeddable(8));
    try std.testing.expect(!font.embeddable(2));
    try std.testing.expect(font.embeddable(2 | 4));
    try std.testing.expect(font.embeddable(2 | 8));
    try std.testing.expect(!font.embeddable(0x200));
    try std.testing.expect(!font.embeddable(0x200 | 8));
}

test "officeHasFont" {
    try std.testing.expect(font.officeHasFont("Arial"));
    try std.testing.expect(font.officeHasFont("times new roman"));
    try std.testing.expect(font.officeHasFont("SEGOE UI Semibold"));
    try std.testing.expect(font.officeHasFont("Calibri Light"));
    try std.testing.expect(!font.officeHasFont("Lato"));
    try std.testing.expect(!font.officeHasFont(""));
}

test "synthetic font info and eot layout" {
    const a = std.testing.allocator;
    const ttf = try synthFont(a, .{ .fs_type = 8, .weight = 700, .sel = 1 });
    defer a.free(ttf);
    var fam: [64]u8 = undefined;
    const i = font.info(ttf, &fam).?;
    try std.testing.expectEqualStrings("Demo", i.family);
    try std.testing.expect(i.bold);
    try std.testing.expect(i.italic);
    try std.testing.expectEqual(@as(u16, 8), i.fs_type);
    try std.testing.expectEqual(@as(u8, 11), i.panose[1]);
    try std.testing.expectEqual(@as(u8, 0), i.charset);
    try std.testing.expectEqual(@as(u8, 0x22), i.pitch_family);

    const eot = (try font.eotFromTtf(a, ttf)).?;
    defer a.free(eot);
    const hdr = 82 + (2 + 8 + 2) + (2 + 22 + 2) + (2 + 22 + 2) + (2 + 32 + 2) + 2;
    try std.testing.expectEqual(hdr + ttf.len, eot.len);
    try std.testing.expectEqual(@as(u32, @intCast(eot.len)), std.mem.readInt(u32, eot[0..4], .little));
    try std.testing.expectEqual(@as(u32, @intCast(ttf.len)), std.mem.readInt(u32, eot[4..8], .little));
    try std.testing.expectEqual(@as(u32, 0x00020001), std.mem.readInt(u32, eot[8..12], .little));
    try std.testing.expectEqual(@as(u16, 0x504C), std.mem.readInt(u16, eot[34..36], .little));
    try std.testing.expectEqual(@as(u32, 700), std.mem.readInt(u32, eot[28..32], .little));
    try std.testing.expectEqual(@as(u8, 1), eot[27]);
    try std.testing.expectEqual(@as(u32, 0xAABBCCDD), std.mem.readInt(u32, eot[60..64], .little));
    try std.testing.expectEqual(@as(u16, 8), std.mem.readInt(u16, eot[82..84], .little));
    try std.testing.expectEqualSlices(u8, "D\x00e\x00m\x00o\x00", eot[84..92]);
    try std.testing.expectEqualSlices(u8, ttf, eot[hdr..]);
}

test "synthetic restricted font is not embedded" {
    const a = std.testing.allocator;
    const ttf = try synthFont(a, .{ .fs_type = 2 });
    defer a.free(ttf);
    try std.testing.expect((try font.eotFromTtf(a, ttf)) == null);
}

test "synthetic non-ascii family decodes to utf8" {
    const a = std.testing.allocator;
    const ttf = try synthFont(a, .{ .family_utf16 = &[_]u16{ 'C', 'a', 'f', 0xE9, 0xD83D, 0xDE00 } });
    defer a.free(ttf);
    var fam: [64]u8 = undefined;
    try std.testing.expectEqualStrings("Caf\u{E9}\u{1F600}", font.info(ttf, &fam).?.family);
    var tiny: [5]u8 = undefined;
    try std.testing.expectEqualStrings("Caf\u{E9}", font.info(ttf, &tiny).?.family);
}

test "arial regular and bold from Windows fonts" {
    const a = std.testing.allocator;
    const reg = try readFont(a, "arial.ttf");
    defer a.free(reg);
    const bold = try readFont(a, "arialbd.ttf");
    defer a.free(bold);
    var fam: [128]u8 = undefined;
    const r = font.info(reg, &fam).?;
    try std.testing.expectEqualStrings("Arial", r.family);
    try std.testing.expect(!r.bold and !r.italic);
    try std.testing.expect(font.embeddable(r.fs_type));
    var fam2: [128]u8 = undefined;
    const b = font.info(bold, &fam2).?;
    try std.testing.expectEqualStrings("Arial", b.family);
    try std.testing.expect(b.bold and !b.italic);

    const eot = (try font.eotFromTtf(a, reg)).?;
    defer a.free(eot);
    try std.testing.expectEqual(@as(u32, @intCast(eot.len)), std.mem.readInt(u32, eot[0..4], .little));
    const fsz = std.mem.readInt(u32, eot[4..8], .little);
    try std.testing.expectEqual(reg.len, fsz);
    try std.testing.expectEqual(@as(u16, 0x504C), std.mem.readInt(u16, eot[34..36], .little));
    try std.testing.expectEqualSlices(u8, reg, eot[eot.len - reg.len ..]);
    try std.testing.expect(eot.len > reg.len + 82);
}

test "arial italic flags" {
    const a = std.testing.allocator;
    const bi = try readFont(a, "arialbi.ttf");
    defer a.free(bi);
    var fam: [128]u8 = undefined;
    const i = font.info(bi, &fam).?;
    try std.testing.expect(i.bold and i.italic);
}

test "garbage and truncated input never panics" {
    const a = std.testing.allocator;
    var prng = std.Random.DefaultPrng.init(0x5EED);
    const rnd = prng.random();
    var fam: [64]u8 = undefined;
    var buf: [4096]u8 = undefined;
    var n: usize = 0;
    while (n < 300) : (n += 1) {
        const len = rnd.uintLessThan(usize, buf.len);
        rnd.bytes(buf[0..len]);
        if (len >= 4 and n % 2 == 0) std.mem.writeInt(u32, buf[0..4], 0x00010000, .big);
        _ = font.info(buf[0..len], &fam);
        if (try font.eotFromTtf(a, buf[0..len])) |e| a.free(e);
    }
    const ttf = try synthFont(a, .{});
    defer a.free(ttf);
    var cut: usize = 0;
    while (cut <= ttf.len) : (cut += 1) {
        _ = font.info(ttf[0..cut], &fam);
        if (try font.eotFromTtf(a, ttf[0..cut])) |e| a.free(e);
    }
    const mut = try a.dupe(u8, ttf);
    defer a.free(mut);
    n = 0;
    while (n < 2000) : (n += 1) {
        @memcpy(mut, ttf);
        const k = 1 + rnd.uintLessThan(usize, 4);
        var j: usize = 0;
        while (j < k) : (j += 1) mut[rnd.uintLessThan(usize, mut.len)] = rnd.int(u8);
        _ = font.info(mut, &fam);
        if (try font.eotFromTtf(a, mut)) |e| a.free(e);
    }
}
