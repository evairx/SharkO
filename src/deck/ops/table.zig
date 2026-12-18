const std = @import("std");
const model = @import("../model.zig");
const types = @import("types.zig");
const text = @import("text.zig");
const geometry = @import("geometry.zig");

const A = std.mem.Allocator;
const Cell = model.Cell;
const Table = model.Table;
const Element = model.Element;
const Box = types.Box;

fn styled(src: *const Cell) Cell {
    return .{
        .text = .{
            .base = text.styleAt(&src.text, 0),
            .@"align" = src.text.@"align",
            .anchor = src.text.anchor,
            .line_height = src.text.line_height,
            .list = src.text.list,
            .auto_height = src.text.auto_height,
        },
        .fill = src.fill,
        .pad = src.pad,
        .valign = src.valign,
    };
}

fn markMerged(t: *Table, r0: usize, r1: usize, c0: usize, c1: usize) void {
    for (r0..@min(r1, t.rows)) |r| {
        for (c0..@min(c1, t.cols)) |c| t.cell(r, c).merged = true;
    }
}

fn sum(values: []const f32) f32 {
    var s: f32 = 0;
    for (values) |v| s += v;
    return s;
}

pub fn tableInsertRows(a: A, t: *Table, at_in: usize, count: usize) !void {
    if (count == 0 or t.rows == 0 or t.cols == 0 or t.rows + count > std.math.maxInt(u16)) return;
    const at = @min(at_in, t.rows);
    const cols: usize = t.cols;
    const old_rows: usize = t.rows;
    try t.cells.ensureTotalCapacity(a, (old_rows + count) * cols);
    try t.row_h.ensureTotalCapacity(a, old_rows + count);
    const src_old: usize = if (at > 0) at - 1 else 0;
    const height = t.row_h.items[src_old];
    const old_total = old_rows * cols;
    t.cells.items.len = (old_rows + count) * cols;
    const items = t.cells.items;
    std.mem.copyBackwards(Cell, items[(at + count) * cols ..], items[at * cols .. old_total]);
    const src: usize = if (at > 0) at - 1 else count;
    for (at..at + count) |nr| {
        for (0..cols) |c| items[nr * cols + c] = styled(&items[src * cols + c]);
    }
    for (0..count) |_| t.row_h.insertAssumeCapacity(at, height);
    t.rows += @intCast(count);
    for (0..at) |r| {
        for (0..cols) |c| {
            const cell = t.cell(r, c);
            if (cell.merged or cell.row_span < 2 or r + cell.row_span <= at) continue;
            const cs: usize = cell.col_span;
            cell.row_span = @intCast(@min(255, @as(usize, cell.row_span) + count));
            markMerged(t, at, at + count, c, c + cs);
        }
    }
}

pub fn tableDeleteRow(a: A, t: *Table, at: usize) void {
    if (t.rows <= 1 or at >= t.rows) return;
    const cols: usize = t.cols;
    for (0..cols) |c| {
        const cell = t.cell(at, c);
        if (cell.merged or cell.row_span < 2) continue;
        const next = t.cell(at + 1, c);
        next.text.deinit(a);
        var moved = cell.*;
        moved.row_span -= 1;
        moved.merged = false;
        next.* = moved;
        cell.text = .{};
    }
    for (0..at) |r| {
        for (0..cols) |c| {
            const cell = t.cell(r, c);
            if (!cell.merged and cell.row_span > 1 and r + cell.row_span > at) cell.row_span -= 1;
        }
    }
    for (t.cells.items[at * cols .. (at + 1) * cols]) |*c| c.deinit(a);
    const items = t.cells.items;
    std.mem.copyForwards(Cell, items[at * cols ..], items[(at + 1) * cols ..]);
    t.cells.items.len -= cols;
    _ = t.row_h.orderedRemove(at);
    t.rows -= 1;
}

pub fn tableInsertCols(a: A, t: *Table, at_in: usize, count: usize) !void {
    if (count == 0 or t.rows == 0 or t.cols == 0 or t.cols + count > std.math.maxInt(u16)) return;
    const at = @min(at_in, t.cols);
    const cols: usize = t.cols;
    const rows: usize = t.rows;
    const nc = cols + count;
    var fresh: std.ArrayListUnmanaged(Cell) = .{};
    errdefer fresh.deinit(a);
    try fresh.ensureTotalCapacity(a, rows * nc);
    try t.col_w.ensureTotalCapacity(a, nc);
    const src_col: usize = if (at > 0) at - 1 else 0;
    for (0..rows) |r| {
        const row = t.cells.items[r * cols .. (r + 1) * cols];
        for (0..cols) |c| {
            if (c == at) {
                for (0..count) |_| fresh.appendAssumeCapacity(styled(&row[src_col]));
            }
            fresh.appendAssumeCapacity(row[c]);
        }
        if (at == cols) {
            for (0..count) |_| fresh.appendAssumeCapacity(styled(&row[src_col]));
        }
    }
    var old = t.cells;
    t.cells = fresh;
    old.deinit(a);
    t.cols = @intCast(nc);
    for (0..rows) |r| {
        for (0..at) |c| {
            const cell = t.cell(r, c);
            if (cell.merged or cell.col_span < 2 or c + cell.col_span <= at) continue;
            const rs: usize = cell.row_span;
            cell.col_span = @intCast(@min(255, @as(usize, cell.col_span) + count));
            markMerged(t, r, r + rs, at, at + count);
        }
    }
    var total = sum(t.col_w.items);
    if (total <= 0) total = 100 * @as(f32, @floatFromInt(cols));
    const fnc: f32 = @floatFromInt(nc);
    const factor = @as(f32, @floatFromInt(cols)) / fnc;
    for (t.col_w.items) |*w| w.* *= factor;
    for (0..count) |_| t.col_w.insertAssumeCapacity(at, total / fnc);
}

pub fn tableDeleteCol(a: A, t: *Table, at: usize) void {
    if (t.cols <= 1 or at >= t.cols) return;
    const cols: usize = t.cols;
    const rows: usize = t.rows;
    for (0..rows) |r| {
        const cell = t.cell(r, at);
        if (cell.merged or cell.col_span < 2) continue;
        const next = t.cell(r, at + 1);
        next.text.deinit(a);
        var moved = cell.*;
        moved.col_span -= 1;
        moved.merged = false;
        next.* = moved;
        cell.text = .{};
    }
    for (0..rows) |r| {
        for (0..at) |c| {
            const cell = t.cell(r, c);
            if (!cell.merged and cell.col_span > 1 and c + cell.col_span > at) cell.col_span -= 1;
        }
    }
    const before = sum(t.col_w.items);
    var w: usize = 0;
    for (0..t.cells.items.len) |i| {
        if (i % cols == at) {
            t.cells.items[i].deinit(a);
            continue;
        }
        t.cells.items[w] = t.cells.items[i];
        w += 1;
    }
    t.cells.items.len = w;
    _ = t.col_w.orderedRemove(at);
    t.cols -= 1;
    const after = sum(t.col_w.items);
    if (after > 0 and before > 0) {
        const k = before / after;
        for (t.col_w.items) |*v| v.* *= k;
    }
}

pub fn tableFit(e: *Element) void {
    switch (e.body) {
        .table => |*t| {
            e.w = sum(t.col_w.items);
            e.h = sum(t.row_h.items);
        },
        else => {},
    }
}

fn axisSpan(sizes: []const f32, extent: f32, from: usize, count: usize) [2]f32 {
    const total = sum(sizes);
    const k: f32 = if (total > 0) extent / total else 0;
    const lo = @min(from, sizes.len);
    const hi = @min(from + count, sizes.len);
    const p = sum(sizes[0..lo]);
    return .{ p * k, (p + sum(sizes[lo..hi])) * k };
}

fn axisIndex(sizes: []const f32, extent: f32, v: f32) ?usize {
    const total = sum(sizes);
    if (total <= 0 or v < 0 or v > extent) return null;
    const k = extent / total;
    var p: f32 = 0;
    for (sizes, 0..) |s, i| {
        p += s * k;
        if (v <= p) return i;
    }
    return if (sizes.len > 0) sizes.len - 1 else null;
}

pub fn tableCellAt(e: *const Element, x: f32, y: f32) ?types.CellRef {
    const t = switch (e.body) {
        .table => |*t| t,
        else => return null,
    };
    if (t.rows == 0 or t.cols == 0) return null;
    const p = geometry.unrotate(e, x, y);
    var r = axisIndex(t.row_h.items, e.h, p[1] - e.y) orelse return null;
    var c = axisIndex(t.col_w.items, e.w, p[0] - e.x) orelse return null;
    if (t.cellConst(r, c).merged) {
        const rr = r;
        const cc = c;
        for (0..rr + 1) |r0| {
            for (0..cc + 1) |c0| {
                const o = t.cellConst(r0, c0);
                if (!o.merged and r0 + o.row_span > rr and c0 + o.col_span > cc) {
                    r = r0;
                    c = c0;
                }
            }
        }
    }
    return .{ .r = r, .c = c };
}

pub fn tableCellBox(e: *const Element, r: usize, c: usize) Box {
    const t = switch (e.body) {
        .table => |*t| t,
        else => return geometry.elementBox(e),
    };
    if (r >= t.rows or c >= t.cols) return geometry.elementBox(e);
    const cell = t.cellConst(r, c);
    const rs: usize = if (cell.merged) 1 else cell.row_span;
    const cs: usize = if (cell.merged) 1 else cell.col_span;
    const ys = axisSpan(t.row_h.items, e.h, r, rs);
    const xs = axisSpan(t.col_w.items, e.w, c, cs);
    return .{ .x0 = e.x + xs[0], .y0 = e.y + ys[0], .x1 = e.x + xs[1], .y1 = e.y + ys[1] };
}
