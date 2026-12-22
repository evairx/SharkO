const std = @import("std");
const model = @import("../model.zig");
const xml = @import("xml.zig");
const paint = @import("paint.zig");
const text = @import("text.zig");
const builder = @import("builder.zig");

const Builder = builder.Builder;
const Err = xml.Err;

const h_merge: u8 = 1;
const v_merge: u8 = 2;

fn spans(a: std.mem.Allocator, t: *const model.Table) Err![]u8 {
    const rows: usize = t.rows;
    const cols: usize = t.cols;
    const flags = try a.alloc(u8, rows * cols);
    @memset(flags, 0);
    for (0..rows) |r| {
        for (0..cols) |c| {
            const cell = t.cellConst(r, c);
            if (cell.merged) continue;
            const cs = @min(@max(cell.col_span, 1), cols - c);
            const rs = @min(@max(cell.row_span, 1), rows - r);
            for (0..rs) |dr| {
                for (0..cs) |dc| {
                    if (dr == 0 and dc == 0) continue;
                    flags[(r + dr) * cols + c + dc] |= (if (dc > 0) h_merge else 0) | (if (dr > 0) v_merge else 0);
                }
            }
        }
    }
    return flags;
}

fn sizes(a: std.mem.Allocator, src: []const f32, n: usize, total_px: f32, scale: f64) Err![]i64 {
    const out = try a.alloc(i64, n);
    var sum: f64 = 0;
    for (src) |v| sum += @max(v, 0);
    const total = @max(@as(f64, total_px) * scale, 12700 * @as(f64, @floatFromInt(n)));
    const even = src.len != n or !(sum > 0);
    for (out, 0..) |*o, i| {
        const share: f64 = if (even) 1 / @as(f64, @floatFromInt(n)) else @max(src[i], 0) / sum;
        o.* = @max(12700, xml.round(share * total));
    }
    return out;
}

fn anchorName(a: model.Anchor) []const u8 {
    return switch (a) {
        .top => "t",
        .middle => "ctr",
        .bottom => "b",
    };
}

fn tableCell(s: *Builder, el: *const model.Element, t: *const model.Table, c: *const model.Cell, flags: u8, cs: usize, rs: usize) Err!void {
    const b = &s.nodes;
    const scale = s.ctx.scale;
    if (flags != 0) {
        try b.print("<a:tc{s}{s}><a:txBody><a:bodyPr/><a:lstStyle/><a:p/></a:txBody><a:tcPr/></a:tc>", .{
            if (flags & h_merge != 0) " hMerge=\"1\"" else "",
            if (flags & v_merge != 0) " vMerge=\"1\"" else "",
        });
        return;
    }
    try b.raw("<a:tc");
    if (cs > 1) try b.print(" gridSpan=\"{d}\"", .{cs});
    if (rs > 1) try b.print(" rowSpan=\"{d}\"", .{rs});
    try b.raw("><a:txBody><a:bodyPr/><a:lstStyle/>");
    try text.paragraphs(b, &c.text, s.env(el.opacity));
    const pad = xml.round(@as(f64, @max(c.pad, 0)) * scale);
    try b.print("</a:txBody><a:tcPr marL=\"{d}\" marR=\"{d}\" marT=\"{d}\" marB=\"{d}\" anchor=\"{s}\">", .{ pad, pad, pad, pad, anchorName(c.valign) });
    inline for (.{ "lnL", "lnR", "lnT", "lnB" }) |tag| try paint.lineTag(b, tag, t.grid, scale, el.opacity);
    if ((c.fill >> 24) != 0) try xml.solidFill(b, c.fill, el.opacity) else try b.raw("<a:noFill/>");
    try b.raw("</a:tcPr></a:tc>");
}

pub fn emit(s: *Builder, el: *const model.Element, t: *const model.Table) Err!void {
    const rows: usize = t.rows;
    const cols: usize = t.cols;
    if (rows == 0 or cols == 0 or t.cells.items.len < rows * cols) return;
    const a = s.ctx.a;
    const flags = try spans(a, t);
    const col_emu = try sizes(a, t.col_w.items, cols, el.w, s.ctx.scale);
    const row_emu = try sizes(a, t.row_h.items, rows, el.h, s.ctx.scale);
    var cx: i64 = 0;
    for (col_emu) |v| cx += v;
    var cy: i64 = 0;
    for (row_emu) |v| cy += v;
    const id = s.nextId();
    const b = &s.nodes;
    try b.print("<p:graphicFrame><p:nvGraphicFramePr><p:cNvPr id=\"{d}\" name=\"Table {d}\"{s}/><p:cNvGraphicFramePr><a:graphicFrameLocks noGrp=\"1\"/></p:cNvGraphicFramePr><p:nvPr/></p:nvGraphicFramePr>", .{ id, id, s.eye() });
    var f = s.frame(el.x, el.y, el.w, el.h, 0);
    f.cx = cx;
    f.cy = cy;
    try builder.xfrm(b, "p:xfrm", f);
    try b.raw("<a:graphic><a:graphicData uri=\"http://schemas.openxmlformats.org/drawingml/2006/table\"><a:tbl><a:tblPr/><a:tblGrid>");
    for (col_emu) |w| try b.print("<a:gridCol w=\"{d}\"/>", .{w});
    try b.raw("</a:tblGrid>");
    for (0..rows) |r| {
        try b.print("<a:tr h=\"{d}\">", .{row_emu[r]});
        for (0..cols) |c| {
            const cl = t.cellConst(r, c);
            const cs = @min(@max(cl.col_span, 1), cols - c);
            const rs = @min(@max(cl.row_span, 1), rows - r);
            try tableCell(s, el, t, cl, flags[r * cols + c], cs, rs);
        }
        try b.raw("</a:tr>");
    }
    try b.raw("</a:tbl></a:graphicData></a:graphic></p:graphicFrame>");
}
