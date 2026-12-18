const std = @import("std");
const model = @import("../model.zig");
const types = @import("types.zig");
const text = @import("text.zig");
const geometry = @import("geometry.zig");

const A = std.mem.Allocator;
const Element = model.Element;
const Slide = model.Slide;
const Ids = types.Ids;
const IdList = types.IdList;
const inIds = types.inIds;

pub fn addText(a: A, slide: *Slide, x: f32, y: f32, w: f32, bytes: []const u8, style: model.RunStyle) !u32 {
    var t: model.Text = .{ .base = style };
    errdefer t.deinit(a);
    try text.setPlain(a, &t, bytes, style);
    const id = slide.newId();
    try slide.elements.append(a, .{ .id = id, .x = x, .y = y, .w = w, .h = style.size * t.line_height, .body = .{ .text = t } });
    return id;
}

pub fn addShape(a: A, slide: *Slide, kind: model.ShapeKind, x: f32, y: f32, w: f32, h: f32, fill: model.Fill) !u32 {
    const id = slide.newId();
    try slide.elements.append(a, .{ .id = id, .x = x, .y = y, .w = w, .h = h, .fill = fill, .body = .{ .shape = kind } });
    return id;
}

pub fn addImage(a: A, slide: *Slide, asset: []const u8, natural_w: f32, natural_h: f32, canvas_w: f32, canvas_h: f32) !u32 {
    var w = natural_w;
    var h = natural_h;
    const max_w = canvas_w * 0.6;
    const max_h = canvas_h * 0.6;
    if (w <= 0 or h <= 0) {
        w = max_w;
        h = max_h;
    } else {
        const k = @min(1, @min(max_w / w, max_h / h));
        w *= k;
        h *= k;
    }
    const id = slide.newId();
    try slide.elements.append(a, .{
        .id = id,
        .x = (canvas_w - w) / 2,
        .y = (canvas_h - h) / 2,
        .w = w,
        .h = h,
        .body = .{ .image = .{ .asset = model.AssetName.of(asset), .natural_w = natural_w, .natural_h = natural_h, .fit = .cover } },
    });
    return id;
}

pub fn addSvg(a: A, slide: *Slide, source: []const u8, color: u32, x: f32, y: f32, w: f32, h: f32) !u32 {
    var s: model.Svg = .{ .color = color };
    errdefer s.deinit(a);
    try s.source.appendSlice(a, source);
    const id = slide.newId();
    try slide.elements.append(a, .{ .id = id, .x = x, .y = y, .w = w, .h = h, .body = .{ .svg = s } });
    return id;
}

pub fn addTable(a: A, slide: *Slide, rows_in: u16, cols_in: u16, x: f32, y: f32, w: f32, h: f32) !u32 {
    const rows = @max(rows_in, 1);
    const cols = @max(cols_in, 1);
    var t: model.Table = .{ .rows = rows, .cols = cols };
    errdefer t.deinit(a);
    try t.col_w.appendNTimes(a, w / @as(f32, @floatFromInt(cols)), cols);
    try t.row_h.appendNTimes(a, h / @as(f32, @floatFromInt(rows)), rows);
    try t.cells.ensureTotalCapacity(a, @as(usize, rows) * cols);
    for (0..@as(usize, rows) * cols) |_| t.cells.appendAssumeCapacity(.{ .text = .{ .base = .{ .size = 18 } } });
    const id = slide.newId();
    try slide.elements.append(a, .{ .id = id, .x = x, .y = y, .w = w, .h = h, .body = .{ .table = t } });
    return id;
}

pub fn removeIds(a: A, slide: *Slide, ids: Ids) void {
    var w: usize = 0;
    for (0..slide.elements.items.len) |i| {
        const e = &slide.elements.items[i];
        if (inIds(ids, e.id)) {
            e.deinit(a);
            continue;
        }
        slide.elements.items[w] = e.*;
        w += 1;
    }
    slide.elements.items.len = w;
}

pub fn duplicateIds(a: A, slide: *Slide, ids: Ids, dx: f32, dy: f32, out: *IdList) !void {
    try slide.elements.ensureUnusedCapacity(a, ids.len);
    try out.ensureUnusedCapacity(a, ids.len);
    var i: usize = 0;
    while (i < slide.elements.items.len) : (i += 1) {
        if (!inIds(ids, slide.elements.items[i].id)) continue;
        var copy = try slide.elements.items[i].clone(a);
        copy.id = slide.newId();
        copy.x += dx;
        copy.y += dy;
        slide.elements.insertAssumeCapacity(i + 1, copy);
        out.appendAssumeCapacity(copy.id);
        i += 1;
    }
}

pub fn cloneIds(a: A, slide: *const Slide, ids: Ids) ![]Element {
    var list: std.ArrayListUnmanaged(Element) = .{};
    errdefer {
        for (list.items) |*e| e.deinit(a);
        list.deinit(a);
    }
    for (slide.elements.items) |*e| {
        if (!inIds(ids, e.id)) continue;
        var copy = try e.clone(a);
        list.append(a, copy) catch |err| {
            copy.deinit(a);
            return err;
        };
    }
    return list.toOwnedSlice(a);
}

pub fn freeElements(a: A, elems: []Element) void {
    for (elems) |*e| e.deinit(a);
    a.free(elems);
}

pub fn pasteElements(a: A, slide: *Slide, elems: []const Element, dx: f32, dy: f32, out: *IdList) !void {
    try slide.elements.ensureUnusedCapacity(a, elems.len);
    try out.ensureUnusedCapacity(a, elems.len);
    for (elems) |*e| {
        var copy = try e.clone(a);
        copy.id = slide.newId();
        copy.x += dx;
        copy.y += dy;
        slide.elements.appendAssumeCapacity(copy);
        out.appendAssumeCapacity(copy.id);
    }
}

pub fn reorder(slide: *Slide, ids: Ids, order: types.Order) void {
    const items = slide.elements.items;
    const n = items.len;
    switch (order) {
        .front => {
            var block: usize = 0;
            var open = false;
            for (0..n) |i| {
                if (inIds(ids, items[i].id)) {
                    if (!open) {
                        block = i;
                        open = true;
                    }
                } else if (open) {
                    std.mem.rotate(Element, items[block .. i + 1], i - block);
                    block += 1;
                }
            }
        },
        .back => {
            var w: usize = 0;
            for (0..n) |i| {
                if (inIds(ids, items[i].id)) {
                    std.mem.rotate(Element, items[w .. i + 1], i - w);
                    w += 1;
                }
            }
        },
        .forward => {
            if (n < 2) return;
            var i = n - 1;
            while (i > 0) {
                i -= 1;
                if (inIds(ids, items[i].id) and !inIds(ids, items[i + 1].id)) std.mem.swap(Element, &items[i], &items[i + 1]);
            }
        },
        .backward => {
            var i: usize = 1;
            while (i < n) : (i += 1) {
                if (inIds(ids, items[i].id) and !inIds(ids, items[i - 1].id)) std.mem.swap(Element, &items[i], &items[i - 1]);
            }
        },
    }
}

pub fn alignIds(slide: *Slide, ids: Ids, how: types.AlignTo, to_slide: bool, canvas_w: f32, canvas_h: f32) void {
    var count: usize = 0;
    for (slide.elements.items) |*e| {
        if (inIds(ids, e.id)) count += 1;
    }
    if (count == 0) return;
    const target: types.Box = if (to_slide or count == 1)
        .{ .x0 = 0, .y0 = 0, .x1 = canvas_w, .y1 = canvas_h }
    else
        geometry.bounds(slide, ids).?;
    for (slide.elements.items) |*e| {
        if (!inIds(ids, e.id)) continue;
        const b = geometry.rotatedBox(e);
        switch (how) {
            .left => e.x += target.x0 - b.x0,
            .right => e.x += target.x1 - b.x1,
            .hcenter => e.x += (target.x0 + target.x1) / 2 - (b.x0 + b.x1) / 2,
            .top => e.y += target.y0 - b.y0,
            .bottom => e.y += target.y1 - b.y1,
            .vmiddle => e.y += (target.y0 + target.y1) / 2 - (b.y0 + b.y1) / 2,
        }
    }
}

const max_distribute = 256;

pub fn distribute(slide: *Slide, ids: Ids, horizontal: bool) void {
    var idx: [max_distribute]usize = undefined;
    var n: usize = 0;
    for (slide.elements.items, 0..) |*e, i| {
        if (n < max_distribute and inIds(ids, e.id)) {
            idx[n] = i;
            n += 1;
        }
    }
    if (n < 3) return;
    var lo: [max_distribute]f32 = undefined;
    var hi: [max_distribute]f32 = undefined;
    for (0..n) |k| {
        const b = geometry.rotatedBox(&slide.elements.items[idx[k]]);
        lo[k] = if (horizontal) b.x0 else b.y0;
        hi[k] = if (horizontal) b.x1 else b.y1;
    }
    var i: usize = 1;
    while (i < n) : (i += 1) {
        var j = i;
        while (j > 0 and lo[j - 1] > lo[j]) : (j -= 1) {
            std.mem.swap(f32, &lo[j - 1], &lo[j]);
            std.mem.swap(f32, &hi[j - 1], &hi[j]);
            std.mem.swap(usize, &idx[j - 1], &idx[j]);
        }
    }
    var end = hi[0];
    var sum: f32 = 0;
    for (0..n) |k| {
        end = @max(end, hi[k]);
        sum += hi[k] - lo[k];
    }
    const gap = (end - lo[0] - sum) / @as(f32, @floatFromInt(n - 1));
    var cursor = hi[0] + gap;
    for (1..n) |k| {
        const e = &slide.elements.items[idx[k]];
        const delta = cursor - lo[k];
        if (horizontal) e.x += delta else e.y += delta;
        cursor += (hi[k] - lo[k]) + gap;
    }
}

pub fn moveIds(slide: *Slide, ids: Ids, dx: f32, dy: f32) void {
    for (slide.elements.items) |*e| {
        if (!inIds(ids, e.id)) continue;
        e.x += dx;
        e.y += dy;
    }
}
