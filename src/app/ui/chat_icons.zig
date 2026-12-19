//! The chat's line icons (Tabler, as the developer handed them), rasterized
//! once per size and color for the message canvas.

const std = @import("std");
const motor = @import("motor");
const chat_log = @import("chat_log.zig");
const ui = motor.ui;
const gpu = motor.renderer;
const svg = motor.svg;

fn tabler(comptime width: []const u8, comptime inner: []const u8) []const u8 {
    return "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"24\" height=\"24\" viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"" ++ width ++ "\" stroke-linecap=\"round\" stroke-linejoin=\"round\">" ++ inner ++ "</svg>";
}

pub const copy_svg = tabler("1.75", "<path stroke=\"none\" d=\"M0 0h24v24H0z\" fill=\"none\" /><path d=\"M7 5a2 2 0 0 1 2 -2h10a2 2 0 0 1 2 2v10a2 2 0 0 1 -2 2h-10a2 2 0 0 1 -2 -2l0 -10\" /><path d=\"M17 17v2a2 2 0 0 1 -2 2h-10a2 2 0 0 1 -2 -2v-10a2 2 0 0 1 2 -2h2\" />");
pub const undo_svg = tabler("1.75", "<path stroke=\"none\" d=\"M0 0h24v24H0z\" fill=\"none\" /><path d=\"M9 14l-4 -4l4 -4\" /><path d=\"M5 10h11a4 4 0 1 1 0 8h-1\" />");
pub const refresh_svg = tabler("2", "<path stroke=\"none\" d=\"M0 0h24v24H0z\" fill=\"none\" /><path d=\"M20 11a8.1 8.1 0 0 0 -15.5 -2m-.5 -4v4h4\" /><path d=\"M4 13a8.1 8.1 0 0 0 15.5 2m.5 4v-4h-4\" />");
pub const file_svg = tabler("2", "<path stroke=\"none\" d=\"M0 0h24v24H0z\" fill=\"none\" /><path d=\"M14 3v4a1 1 0 0 0 1 1h4\" /><path d=\"M17 21h-10a2 2 0 0 1 -2 -2v-14a2 2 0 0 1 2 -2h7l5 5v11a2 2 0 0 1 -2 2\" />");
pub const text_size_svg = tabler("2", "<path stroke=\"none\" d=\"M0 0h24v24H0z\" fill=\"none\" /><path d=\"M3 7v-2h13v2\" /><path d=\"M10 5v14\" /><path d=\"M12 19h-4\" /><path d=\"M15 13v-1h6v1\" /><path d=\"M18 12v7\" /><path d=\"M17 19h2\" />");
pub const check_svg = tabler("2", "<path d=\"M5 12l5 5l10 -10\" />");
pub const photo_svg = tabler("2", "<path d=\"M15 8h.01\" /><path d=\"M3 6a3 3 0 0 1 3 -3h12a3 3 0 0 1 3 3v12a3 3 0 0 1 -3 3h-12a3 3 0 0 1 -3 -3v-12z\" /><path d=\"M3 16l5 -5c.928 -.893 2.072 -.893 3 0l5 5\" /><path d=\"M14 14l1 -1c.928 -.893 2.072 -.893 3 0l3 3\" />");
pub const shape_svg = tabler("2", "<path d=\"M12 3l-4 7h8z\" /><path d=\"M14 17a3 3 0 1 0 6 0a3 3 0 1 0 -6 0\" /><path d=\"M4 15a1 1 0 0 1 1 -1h4a1 1 0 0 1 1 1v4a1 1 0 0 1 -1 1h-4a1 1 0 0 1 -1 -1z\" />");
pub const vector_svg = tabler("2", "<path d=\"M3 4a1 1 0 0 1 1 -1h2a1 1 0 0 1 1 1v2a1 1 0 0 1 -1 1h-2a1 1 0 0 1 -1 -1z\" /><path d=\"M17 18a1 1 0 0 1 1 -1h2a1 1 0 0 1 1 1v2a1 1 0 0 1 -1 1h-2a1 1 0 0 1 -1 -1z\" /><path d=\"M7 5h7\" /><path d=\"M10 19h7\" /><path d=\"M7 5.5a5 6.5 0 0 1 5 6.5a5 6.5 0 0 0 5 6.5\" />");
pub const table_svg = tabler("2", "<path d=\"M3 5a2 2 0 0 1 2 -2h14a2 2 0 0 1 2 2v14a2 2 0 0 1 -2 2h-14a2 2 0 0 1 -2 -2v-14z\" /><path d=\"M3 10h18\" /><path d=\"M10 3v18\" />");

pub const arrow_down_svg = tabler("2", "<path stroke=\"none\" d=\"M0 0h24v24H0z\" fill=\"none\" /><path d=\"M12 5l0 14\" /><path d=\"M18 13l-6 6\" /><path d=\"M6 13l6 6\" />");

pub const Icon = enum(u8) { copy, check, undo, refresh, file, text_size, photo, shape, vector, table, arrow_down };

pub fn source(ic: Icon) []const u8 {
    return switch (ic) {
        .copy => copy_svg,
        .check => check_svg,
        .undo => undo_svg,
        .refresh => refresh_svg,
        .file => file_svg,
        .text_size => text_size_svg,
        .photo => photo_svg,
        .shape => shape_svg,
        .vector => vector_svg,
        .table => table_svg,
        .arrow_down => arrow_down_svg,
    };
}

pub fn forRef(kind: chat_log.RefKind) Icon {
    return switch (kind) {
        .text => .text_size,
        .image => .photo,
        .shape => .shape,
        .svg => .vector,
        .table => .table,
    };
}

pub fn refSource(kind: chat_log.RefKind) []const u8 {
    return source(forRef(kind));
}

const max_entries = 48;

const Entry = struct {
    key: u64,
    img: gpu.Image,
    bgra: []u8,
};

pub const Cache = struct {
    a: std.mem.Allocator = undefined,
    entries: std.ArrayListUnmanaged(*Entry) = .{},

    pub fn init(a: std.mem.Allocator) Cache {
        return .{ .a = a };
    }

    pub fn deinit(self: *Cache) void {
        self.drop(null);
        self.entries.deinit(self.a);
    }

    fn drop(self: *Cache, rr: ?*gpu.Renderer) void {
        for (self.entries.items) |e| {
            if (rr) |r| r.freeImage(&e.img);
            self.a.free(e.bgra);
            self.a.destroy(e);
        }
        self.entries.clearRetainingCapacity();
    }

    /// The icon `px_f` device px wide in `argb` (straight alpha).
    pub fn get(self: *Cache, rr: *gpu.Renderer, ic: Icon, px_f: f32, argb: u32) ?*gpu.Image {
        const px: u32 = @intFromFloat(std.math.clamp(@round(px_f), 4, 128));
        const key: u64 = (@as(u64, @intFromEnum(ic)) << 40) | (@as(u64, px) << 32) | argb;
        for (self.entries.items) |e| {
            if (e.key == key) return &e.img;
        }
        if (self.entries.items.len >= max_entries) self.drop(rr);
        const e = self.a.create(Entry) catch return null;
        const bytes = self.a.alloc(u8, @as(usize, px) * px * 4) catch {
            self.a.destroy(e);
            return null;
        };
        var doc = svg.parse(self.a, source(ic)) catch {
            self.a.free(bytes);
            self.a.destroy(e);
            return null;
        };
        defer doc.deinit();
        const side: i32 = @intCast(px);
        svg.rasterizeInto(&doc, bytes, side, side, .{
            .r = @as(f32, @floatFromInt((argb >> 16) & 0xFF)) / 255,
            .g = @as(f32, @floatFromInt((argb >> 8) & 0xFF)) / 255,
            .b = @as(f32, @floatFromInt(argb & 0xFF)) / 255,
            .a = @as(f32, @floatFromInt(argb >> 24)) / 255,
        }, 1);
        e.* = .{ .key = key, .bgra = bytes, .img = .{ .id = ui.newImageId(), .w = side, .h = side, .bgra = bytes } };
        self.entries.append(self.a, e) catch {
            self.a.free(bytes);
            self.a.destroy(e);
            return null;
        };
        return &e.img;
    }
};

test "every chat icon parses" {
    for (std.enums.values(Icon)) |ic| {
        var doc = try svg.parse(std.testing.allocator, source(ic));
        doc.deinit();
    }
}
