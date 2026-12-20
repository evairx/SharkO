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

pub const eye_svg = tabler("2", "<path d=\"M10 12a2 2 0 1 0 4 0a2 2 0 0 0 -4 0\" /><path d=\"M21 12c-2.4 4 -5.4 6 -9 6c-3.6 0 -6.6 -2 -9 -6c2.4 -4 5.4 -6 9 -6c3.6 0 6.6 2 9 6\" />");
pub const presentation_svg = tabler("2", "<path d=\"M3 4l18 0\" /><path d=\"M4 4v10a2 2 0 0 0 2 2h12a2 2 0 0 0 2 -2v-10\" /><path d=\"M12 16l0 4\" /><path d=\"M9 20l6 0\" /><path d=\"M8 12l3 -3l2 2l3 -3\" />");
pub const pencil_svg = tabler("2", "<path d=\"M4 20h4l10.5 -10.5a2.828 2.828 0 1 0 -4 -4l-10.5 10.5v4\" /><path d=\"M13.5 6.5l4 4\" />");
pub const trash_svg = tabler("2", "<path d=\"M4 7l16 0\" /><path d=\"M10 11l0 6\" /><path d=\"M14 11l0 6\" /><path d=\"M5 7l1 12a2 2 0 0 0 2 2h8a2 2 0 0 0 2 -2l1 -12\" /><path d=\"M9 7v-3a1 1 0 0 1 1 -1h4a1 1 0 0 1 1 1v3\" />");
pub const palette_svg = tabler("2", "<path d=\"M12 21a9 9 0 0 1 0 -18c4.97 0 9 3.582 9 8c0 1.06 -.474 2.078 -1.318 2.828c-.844 .75 -1.989 1.172 -3.182 1.172h-2.5a2 2 0 0 0 -1 3.75a1.3 1.3 0 0 1 -1 2.25\" /><path d=\"M7.5 10.5a1 1 0 1 0 2 0a1 1 0 1 0 -2 0\" /><path d=\"M11.5 7.5a1 1 0 1 0 2 0a1 1 0 1 0 -2 0\" /><path d=\"M15.5 10.5a1 1 0 1 0 2 0a1 1 0 1 0 -2 0\" />");
pub const stack_svg = tabler("2", "<path d=\"M12 4l-8 4l8 4l8 -4l-8 -4\" /><path d=\"M4 12l8 4l8 -4\" /><path d=\"M4 16l8 4l8 -4\" />");
pub const arrows_svg = tabler("2", "<path d=\"M3 8l4 -4l4 4\" /><path d=\"M7 4l0 9\" /><path d=\"M13 16l4 4l4 -4\" /><path d=\"M17 10l0 10\" />");
pub const circle_svg = tabler("2", "<path d=\"M3 12a9 9 0 1 0 18 0a9 9 0 1 0 -18 0\" />");
pub const circle_check_svg = tabler("2", "<path d=\"M3 12a9 9 0 1 0 18 0a9 9 0 1 0 -18 0\" /><path d=\"M9 12l2 2l4 -4\" />");
pub const circle_dot_svg = tabler("2", "<path d=\"M10.5 12a1.5 1.5 0 1 0 3 0a1.5 1.5 0 1 0 -3 0\" /><path d=\"M3 12a9 9 0 1 0 18 0a9 9 0 1 0 -18 0\" />");
pub const x_svg = tabler("2", "<path d=\"M18 6l-12 12\" /><path d=\"M6 6l12 12\" />");
pub const circle_x_svg = tabler("2", "<path d=\"M3 12a9 9 0 1 0 18 0a9 9 0 1 0 -18 0\" /><path d=\"M10 10l4 4m0 -4l-4 4\" />");
pub const message_question_svg = tabler("2", "<path d=\"M8 9h8\" /><path d=\"M8 13h6\" /><path d=\"M14 18h-1l-5 3v-3h-2a3 3 0 0 1 -3 -3v-8a3 3 0 0 1 3 -3h12a3 3 0 0 1 3 3v4.5\" /><path d=\"M19 22v.01\" /><path d=\"M19 19a2.003 2.003 0 0 0 .914 -3.782a1.98 1.98 0 0 0 -2.414 .483\" />");
pub const list_check_svg = tabler("2", "<path d=\"M3.5 5.5l1.5 1.5l2.5 -2.5\" /><path d=\"M3.5 11.5l1.5 1.5l2.5 -2.5\" /><path d=\"M3.5 17.5l1.5 1.5l2.5 -2.5\" /><path d=\"M11 6l9 0\" /><path d=\"M11 12l9 0\" /><path d=\"M11 18l9 0\" />");

pub const help_circle_svg = tabler("2", "<path d=\"M3 12a9 9 0 1 0 18 0a9 9 0 1 0 -18 0\" /><path d=\"M12 17v.01\" /><path d=\"M12 13.5a1.5 1.5 0 0 1 1 -1.5a2.6 2.6 0 1 0 -3 -4\" />");
pub const chevron_left_svg = tabler("2", "<path d=\"M15 6l-6 6l6 6\" />");
pub const chevron_right_svg = tabler("2", "<path d=\"M9 6l6 6l-6 6\" />");
pub const chevron_down_svg = tabler("2", "<path d=\"M6 9l6 6l6 -6\" />");
pub const chevron_up_svg = tabler("2", "<path d=\"M6 15l6 -6l6 6\" />");
pub const arrow_right_svg = tabler("2", "<path d=\"M5 12l14 0\" /><path d=\"M13 18l6 -6\" /><path d=\"M13 6l6 6\" />");

pub const Icon = enum(u8) { copy, check, undo, refresh, file, text_size, photo, shape, vector, table, arrow_down, eye, presentation, pencil, trash, palette, stack, arrows, circle, circle_check, circle_dot, x, list_check, message_question, help_circle, chevron_left, chevron_right, chevron_down, chevron_up, arrow_right, circle_x };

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
        .eye => eye_svg,
        .presentation => presentation_svg,
        .pencil => pencil_svg,
        .trash => trash_svg,
        .palette => palette_svg,
        .stack => stack_svg,
        .arrows => arrows_svg,
        .circle => circle_svg,
        .circle_check => circle_check_svg,
        .circle_dot => circle_dot_svg,
        .x => x_svg,
        .list_check => list_check_svg,
        .message_question => message_question_svg,
        .help_circle => help_circle_svg,
        .chevron_left => chevron_left_svg,
        .chevron_right => chevron_right_svg,
        .chevron_down => chevron_down_svg,
        .chevron_up => chevron_up_svg,
        .arrow_right => arrow_right_svg,
        .circle_x => circle_x_svg,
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

/// The icon of an agent's action in the chat.
pub fn forAction(icon: chat_log.ActionIcon) Icon {
    return switch (icon) {
        .read => .eye,
        .slide => .presentation,
        .text => .text_size,
        .shape => .shape,
        .vector => .vector,
        .photo => .photo,
        .edit => .pencil,
        .delete => .trash,
        .background => .palette,
        .order => .stack,
        .move => .arrows,
        .duplicate => .copy,
        .ask => .message_question,
        .other => .check,
    };
}

pub fn refSource(kind: chat_log.RefKind) []const u8 {
    return source(forRef(kind));
}

const max_entries = 96;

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
        return self.raster(rr, @as(u64, @intFromEnum(ic)) << 40, source(ic), px_f, argb);
    }

    /// Any SVG markup (a slide's own drawing), `px_f` device px wide, with
    /// `argb` as its currentColor; cached by the markup's hash.
    pub fn getMarkup(self: *Cache, rr: *gpu.Renderer, markup: []const u8, px_f: f32, argb: u32) ?*gpu.Image {
        const h = std.hash.Wyhash.hash(0, markup);
        return self.raster(rr, (@as(u64, 1) << 63) | ((h & 0x7FFFFF) << 40), markup, px_f, argb);
    }

    fn raster(self: *Cache, rr: *gpu.Renderer, tag: u64, markup: []const u8, px_f: f32, argb: u32) ?*gpu.Image {
        const px: u32 = @intFromFloat(std.math.clamp(@round(px_f), 4, 128));
        const key: u64 = tag | (@as(u64, px) << 32) | argb;
        for (self.entries.items) |e| {
            if (e.key == key) return &e.img;
        }
        if (self.entries.items.len >= max_entries) self.drop(rr);
        const e = self.a.create(Entry) catch return null;
        const bytes = self.a.alloc(u8, @as(usize, px) * px * 4) catch {
            self.a.destroy(e);
            return null;
        };
        @memset(bytes, 0);
        var doc = svg.parse(self.a, markup) catch {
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
