const std = @import("std");
const model = @import("../model.zig");
const value = @import("value.zig");
const props = @import("props.zig");

const Map = value.Map;
const Error = value.Error;

pub const max_elements = 2000;
const max_text = 1 << 20;
const max_svg = 4 << 20;
const max_runs = 20000;
const max_url = 2048;
const max_table = 64;

fn textBody(a: std.mem.Allocator, o: Map) Error!model.Text {
    var t: model.Text = .{};
    errdefer t.deinit(a);
    if (value.get(o, "base")) |b| t.base = try props.style(try value.object(b), .{});
    if (try value.optStr(o, "text")) |s| {
        if (s.len > max_text) return error.BadJson;
        try t.text.appendSlice(a, s);
    }
    const len: i64 = @intCast(t.text.items.len);
    if (value.get(o, "runs")) |rv| {
        const items = try value.array(rv);
        for (items[0..@min(items.len, max_runs)]) |x| {
            const ro = try value.object(x);
            const s = try value.optInt(ro, "s", 0, std.math.maxInt(u32), 0);
            const l = try value.optInt(ro, "l", 0, std.math.maxInt(u32), 0);
            const style = if (value.get(ro, "type")) |tv| try props.style(try value.object(tv), t.base) else t.base;
            if (s > len) continue;
            try t.runs.append(a, .{ .start = @intCast(s), .len = @intCast(@min(l, len - s)), .style = style });
        }
    }
    if (value.get(o, "links")) |lv| {
        const items = try value.array(lv);
        for (items[0..@min(items.len, max_runs)]) |x| {
            const lo = try value.object(x);
            const s = try value.optInt(lo, "s", 0, std.math.maxInt(u32), 0);
            const l = try value.optInt(lo, "l", 0, std.math.maxInt(u32), 0);
            const url = (try value.optStr(lo, "url")) orelse "";
            if (s > len or url.len > max_url) continue;
            var link: model.Link = .{ .start = @intCast(s), .len = @intCast(@min(l, len - s)) };
            errdefer link.url.deinit(a);
            try link.url.appendSlice(a, url);
            try t.links.append(a, link);
        }
    }
    t.@"align" = try value.optEnum(model.Align, o, "align", t.@"align");
    t.anchor = try value.optEnum(model.Anchor, o, "anchor", t.anchor);
    t.line_height = try value.optFloat(o, "lineHeight", t.line_height);
    t.list = try value.optEnum(model.ListKind, o, "list", t.list);
    t.auto_height = try value.optBool(o, "autoHeight", t.auto_height);
    t.auto_width = try value.optBool(o, "autoWidth", t.auto_width);
    return t;
}

fn cellOf(a: std.mem.Allocator, v: value.V) Error!model.Cell {
    const o = try value.object(v);
    var c: model.Cell = .{ .text = try textBody(a, o) };
    errdefer c.deinit(a);
    c.fill = try value.optColor(o, "fill", c.fill);
    c.pad = try value.optFloat(o, "pad", c.pad);
    c.valign = try value.optEnum(model.Anchor, o, "valign", c.valign);
    c.col_span = @intCast(try value.optInt(o, "colSpan", 1, 255, 1));
    c.row_span = @intCast(try value.optInt(o, "rowSpan", 1, 255, 1));
    c.merged = try value.optBool(o, "merged", c.merged);
    return c;
}

fn sizes(a: std.mem.Allocator, list: *std.ArrayListUnmanaged(f32), o: Map, k: []const u8, n: usize) Error!void {
    try list.ensureTotalCapacity(a, n);
    if (value.get(o, k)) |v| {
        const items = try value.array(v);
        for (items[0..@min(items.len, n)]) |x| list.appendAssumeCapacity(try value.float(x));
    }
    while (list.items.len < n) list.appendAssumeCapacity(100);
}

fn tableBody(a: std.mem.Allocator, o: Map) Error!model.Table {
    var t: model.Table = .{};
    errdefer t.deinit(a);
    t.rows = @intCast(try value.optInt(o, "rows", 0, max_table, 0));
    t.cols = @intCast(try value.optInt(o, "cols", 0, max_table, 0));
    if (value.get(o, "grid")) |g| t.grid = try props.line(g);
    try sizes(a, &t.col_w, o, "colW", t.cols);
    try sizes(a, &t.row_h, o, "rowH", t.rows);
    const n = @as(usize, t.rows) * t.cols;
    try t.cells.ensureTotalCapacity(a, n);
    if (value.get(o, "cells")) |cv| {
        const items = try value.array(cv);
        for (items[0..@min(items.len, n)]) |x| t.cells.appendAssumeCapacity(try cellOf(a, x));
    }
    while (t.cells.items.len < n) t.cells.appendAssumeCapacity(.{});
    return t;
}

fn imageBody(o: Map) Error!model.Image {
    var im: model.Image = .{};
    if (try value.optStr(o, "asset")) |s| im.asset.set(s);
    im.natural_w = try value.optFloat(o, "naturalW", im.natural_w);
    im.natural_h = try value.optFloat(o, "naturalH", im.natural_h);
    im.fit = try value.optEnum(model.Fit, o, "fit", im.fit);
    im.focus_x = try value.optFloat(o, "focusX", im.focus_x);
    im.focus_y = try value.optFloat(o, "focusY", im.focus_y);
    return im;
}

fn subObject(o: Map, k: []const u8) Error!Map {
    const v = value.get(o, k) orelse return error.BadJson;
    return value.object(v);
}

fn body(a: std.mem.Allocator, o: Map, kind: model.Kind) Error!model.Body {
    switch (kind) {
        .text => return .{ .text = try textBody(a, o) },
        .shape => return .{ .shape = try value.optEnum(model.ShapeKind, o, "shape", .rect) },
        .image => return .{ .image = try imageBody(try subObject(o, "image")) },
        .svg => {
            const so = try subObject(o, "svg");
            var s: model.Svg = .{};
            errdefer s.deinit(a);
            if (try value.optStr(so, "source")) |src| {
                if (src.len > max_svg) return error.BadJson;
                try s.source.appendSlice(a, src);
            }
            s.color = try value.optColor(so, "color", s.color);
            s.stroke_width = try value.optFloat(so, "strokeWidth", s.stroke_width);
            return .{ .svg = s };
        },
        .table => return .{ .table = try tableBody(a, try subObject(o, "table")) },
    }
}

pub fn element(a: std.mem.Allocator, v: value.V, forced: ?model.Kind) Error!model.Element {
    const o = try value.object(v);
    const kind = forced orelse blk: {
        const kv = value.get(o, "kind") orelse return error.BadJson;
        const s = try value.string(kv);
        break :blk std.meta.stringToEnum(model.Kind, s) orelse return error.BadJson;
    };
    var e: model.Element = .{ .body = try body(a, o, kind) };
    errdefer e.deinit(a);
    e.id = @intCast(try value.optInt(o, "id", 0, std.math.maxInt(u32), 0));
    if (value.get(o, "geo")) |gv| {
        const g = try value.object(gv);
        e.x = try value.optFloat(g, "left", 0);
        e.y = try value.optFloat(g, "top", 0);
        e.w = try value.optFloat(g, "width", 0);
        e.h = try value.optFloat(g, "height", 0);
        e.rot = try value.optFloat(g, "rotate", 0);
        e.opacity = try value.optFloat(g, "opacity", 1);
    }
    e.locked = try value.optBool(o, "locked", false);
    e.hidden = try value.optBool(o, "hidden", false);
    if (value.get(o, "fill")) |x| e.fill = try props.fill(x);
    if (value.get(o, "borders")) |x| e.borders = try props.borders(x);
    if (value.get(o, "radii")) |x| e.radii = try props.radii(x);
    if (value.get(o, "shadow")) |x| e.shadow = try props.shadow(x);
    return e;
}
