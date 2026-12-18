const std = @import("std");
const model = @import("../model.zig");
const value = @import("value.zig");
const props = @import("props.zig");
const elements = @import("elements.zig");

const Error = value.Error;
const max_slides = 5000;

fn freeAll(a: std.mem.Allocator, list: *std.ArrayListUnmanaged(model.Element)) void {
    for (list.items) |*e| e.deinit(a);
    list.deinit(a);
}

pub fn manifest(a: std.mem.Allocator, bytes: []const u8, deck: *model.Deck) Error!void {
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const root = try value.object(try value.parse(arena.allocator(), bytes, "{}"));
    if (value.get(root, "schema")) |sv| {
        if (try value.int(sv, 0, 1 << 20) > 1) return error.BadJson;
    }

    var title: std.ArrayListUnmanaged(u8) = .{};
    errdefer title.deinit(deck.a);
    if (try value.optStr(root, "title")) |t| try title.appendSlice(deck.a, t);

    var slides: std.ArrayListUnmanaged(model.Slide) = .{};
    errdefer slides.deinit(deck.a);
    if (value.get(root, "slides")) |sv| {
        const items = try value.array(sv);
        const n = @min(items.len, max_slides);
        try slides.ensureTotalCapacity(deck.a, n);
        for (items[0..n]) |x| {
            const so = try value.object(x);
            var s: model.Slide = .{};
            if (try value.optStr(so, "id")) |id| s.id.set(id);
            slides.appendAssumeCapacity(s);
        }
    }

    var id = deck.id;
    if (try value.optStr(root, "id")) |s| id.set(s);
    var cw = deck.canvas_w;
    var ch = deck.canvas_h;
    if (value.get(root, "canvas")) |cv| {
        const co = try value.object(cv);
        cw = try value.optFloat(co, "w", cw);
        ch = try value.optFloat(co, "h", ch);
    }
    var theme = deck.theme;
    if (value.get(root, "theme")) |tv| {
        const to = try value.object(tv);
        theme.bg = try value.optColor(to, "bg", theme.bg);
        theme.ink = try value.optColor(to, "ink", theme.ink);
        if (try value.optStr(to, "font")) |f| theme.font.set(f);
    }
    const version: u32 = @intCast(try value.optInt(root, "version", 0, std.math.maxInt(u32), deck.version));
    const next: u32 = @intCast(try value.optInt(root, "next_slide", 0, std.math.maxInt(u32), deck.next_slide));
    var recent: model.RecentColors = .{};
    if (value.get(root, "recent_colors")) |rv| switch (rv) {
        .array => |arr| for (arr.items) |x| {
            if (recent.len >= model.max_recent_colors) break;
            const c = value.color(x) catch continue;
            recent.items[recent.len] = c | 0xFF000000;
            recent.len += 1;
        },
        else => {},
    };

    deck.title.deinit(deck.a);
    for (deck.slides.items) |*s| s.deinit(deck.a);
    deck.slides.deinit(deck.a);
    deck.title = title;
    deck.slides = slides;
    deck.id = id;
    deck.canvas_w = cw;
    deck.canvas_h = ch;
    deck.theme = theme;
    deck.version = version;
    deck.next_slide = next;
    deck.recent_colors = recent;
}

pub fn slide(a: std.mem.Allocator, texts: []const u8, skeleton: []const u8, s: *model.Slide) Error!void {
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const ar = arena.allocator();
    const tarr = try value.array(try value.parse(ar, texts, "[]"));
    const root = try value.object(try value.parse(ar, skeleton, "{}"));

    var pool: std.ArrayListUnmanaged(model.Element) = .{};
    defer freeAll(a, &pool);
    for (tarr[0..@min(tarr.len, elements.max_elements)]) |x| {
        var e = try elements.element(a, x, .text);
        pool.append(a, e) catch |err| {
            e.deinit(a);
            return err;
        };
    }
    const taken = try ar.alloc(bool, pool.items.len);
    @memset(taken, false);

    var out: std.ArrayListUnmanaged(model.Element) = .{};
    errdefer freeAll(a, &out);
    if (value.get(root, "elements")) |ev| {
        const items = try value.array(ev);
        for (items[0..@min(items.len, elements.max_elements)]) |x| {
            const xo = try value.object(x);
            if (value.get(xo, "slot")) |sv| {
                const id: u32 = @intCast(try value.int(sv, 0, std.math.maxInt(u32)));
                for (pool.items, 0..) |*pe, i| {
                    if (taken[i] or pe.id != id) continue;
                    try out.append(a, pe.*);
                    pe.* = .{};
                    taken[i] = true;
                    break;
                }
                continue;
            }
            var e = try elements.element(a, x, null);
            out.append(a, e) catch |err| {
                e.deinit(a);
                return err;
            };
        }
    }
    for (pool.items, 0..) |*pe, i| {
        if (taken[i] or out.items.len >= elements.max_elements) continue;
        try out.append(a, pe.*);
        pe.* = .{};
    }

    var bg: model.Background = .theme;
    if (value.get(root, "bg")) |bv| bg = try props.background(bv);
    var next = try value.optInt(root, "next_id", 1, std.math.maxInt(u32), 1);
    for (out.items) |e| next = @max(next, @as(i64, e.id) + 1);

    for (s.elements.items) |*e| e.deinit(a);
    s.elements.deinit(a);
    s.elements = out;
    s.bg = bg;
    s.next_id = @intCast(@min(next, std.math.maxInt(u32)));
}

pub fn clipboard(a: std.mem.Allocator, bytes: []const u8, out: *std.ArrayListUnmanaged(model.Element)) Error!void {
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const items = try value.array(try value.parse(arena.allocator(), bytes, "[]"));
    var tmp: std.ArrayListUnmanaged(model.Element) = .{};
    defer freeAll(a, &tmp);
    for (items[0..@min(items.len, elements.max_elements)]) |x| {
        var e = try elements.element(a, x, null);
        tmp.append(a, e) catch |err| {
            e.deinit(a);
            return err;
        };
    }
    try out.ensureUnusedCapacity(a, tmp.items.len);
    out.appendSliceAssumeCapacity(tmp.items);
    tmp.clearRetainingCapacity();
}
