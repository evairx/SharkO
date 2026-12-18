const std = @import("std");
const model = @import("../model.zig");
const types = @import("types.zig");
const font = @import("font.zig");

const Alloc = std.mem.Allocator;

pub const Font = struct {
    typeface: []const u8,
    panose: ?[10]u8 = null,
    pitch_family: u8 = 34,
    charset: u8 = 0,
    variants: [4]?u32 = .{ null, null, null, null },
};

pub const Embedded = struct {
    fonts: []const Font = &.{},
    files: []const []const u8 = &.{},
};

const Used = struct {
    family: []const u8,
    mask: u4,
};

fn variantBit(bold: bool, italic: bool) u4 {
    return @as(u4, 1) << @intCast(@as(u2, @intFromBool(bold)) + 2 * @as(u2, @intFromBool(italic)));
}

fn note(a: Alloc, used: *std.ArrayListUnmanaged(Used), family: []const u8, bold: bool, italic: bool) Alloc.Error!void {
    if (family.len == 0) return;
    const bit = variantBit(bold, italic);
    for (used.items) |*u| {
        if (std.mem.eql(u8, u.family, family)) {
            u.mask |= bit;
            return;
        }
    }
    try used.append(a, .{ .family = family, .mask = bit });
}

fn noteText(a: Alloc, used: *std.ArrayListUnmanaged(Used), t: *const model.Text) Alloc.Error!void {
    try note(a, used, t.base.font.slice(), t.base.bold, t.base.italic);
    for (t.runs.items) |*r| try note(a, used, r.style.font.slice(), r.style.bold, r.style.italic);
}

fn collect(a: Alloc, deck: *const model.Deck) Alloc.Error![]Used {
    var used: std.ArrayListUnmanaged(Used) = .{};
    try note(a, &used, deck.theme.font.slice(), false, false);
    for (deck.slides.items) |*slide| {
        for (slide.elements.items) |*el| switch (el.body) {
            .text => |*t| try noteText(a, &used, t),
            .table => |*t| for (t.cells.items) |*c| try noteText(a, &used, &c.text),
            else => {},
        };
    }
    return used.items;
}

fn toEot(a: Alloc, ttf: []const u8) ?[]u8 {
    const r = font.eotFromTtf(a, ttf) catch return null;
    return r;
}

pub fn embed(a: Alloc, deck: *const model.Deck, opts: types.Options) Alloc.Error!Embedded {
    const provider = opts.fonts orelse return .{};
    if (!opts.embed_fonts) return .{};
    const used = try collect(a, deck);
    var fonts_out: std.ArrayListUnmanaged(Font) = .{};
    var files: std.ArrayListUnmanaged([]const u8) = .{};
    for (used) |u| {
        if (font.officeHasFont(u.family)) continue;
        var entry: Font = .{ .typeface = u.family };
        var have_info = false;
        var any = false;
        for (0..4) |v| {
            if (u.mask & (@as(u4, 1) << @intCast(v)) == 0) continue;
            const bold = v & 1 != 0;
            const italic = v & 2 != 0;
            const ttf = provider.get(provider.ctx, u.family, bold, italic) orelse continue;
            const eot = toEot(a, ttf) orelse continue;
            try files.append(a, eot);
            entry.variants[v] = @intCast(files.items.len - 1);
            any = true;
            if (!have_info) {
                var name_buf: [128]u8 = undefined;
                if (font.info(ttf, &name_buf)) |info| {
                    have_info = true;
                    entry.charset = info.charset;
                    entry.pitch_family = info.pitch_family;
                    if (!std.mem.allEqual(u8, &info.panose, 0)) entry.panose = info.panose;
                }
            }
        }
        if (any) try fonts_out.append(a, entry);
    }
    return .{ .fonts = fonts_out.items, .files = files.items };
}
