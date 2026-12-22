const std = @import("std");
const model = @import("../model.zig");
const emit = @import("emit.zig");

const W = emit.W;
const E = emit.E;
const Obj = emit.Obj;
const Arr = emit.Arr;

fn textFields(o: *Obj, w: W, t: *const model.Text) E!void {
    try o.key("text");
    try emit.str(w, t.str());
    try o.key("runs");
    var runs = try Arr.begin(w);
    for (t.runs.items) |r| {
        try runs.next();
        var ro = try Obj.begin(w);
        try ro.key("s");
        try emit.int(w, r.start);
        try ro.key("l");
        try emit.int(w, r.len);
        try ro.key("type");
        try emit.style(w, &r.style);
        try ro.end();
    }
    try runs.end();
    try o.key("links");
    var links = try Arr.begin(w);
    for (t.links.items) |l| {
        try links.next();
        var lo = try Obj.begin(w);
        try lo.key("s");
        try emit.int(w, l.start);
        try lo.key("l");
        try emit.int(w, l.len);
        try lo.key("url");
        try emit.str(w, l.url.items);
        try lo.end();
    }
    try links.end();
    try o.key("align");
    try emit.tag(w, t.@"align");
    try o.key("anchor");
    try emit.tag(w, t.anchor);
    try o.key("lineHeight");
    try emit.num(w, t.line_height);
    try o.key("list");
    try emit.tag(w, t.list);
    try o.key("autoHeight");
    try emit.boolean(w, t.auto_height);
    try o.key("autoWidth");
    try emit.boolean(w, t.auto_width);
    try o.key("base");
    try emit.style(w, &t.base);
}

fn geo(o: *Obj, w: W, e: *const model.Element, z: usize) E!void {
    try o.key("geo");
    var g = try Obj.begin(w);
    try g.key("left");
    try emit.num(w, e.x);
    try g.key("top");
    try emit.num(w, e.y);
    try g.key("width");
    try emit.num(w, e.w);
    try g.key("height");
    try emit.num(w, e.h);
    try g.key("zIndex");
    try emit.int(w, z);
    try g.key("rotate");
    try emit.num(w, e.rot);
    try g.key("opacity");
    try emit.num(w, e.opacity);
    try g.end();
}

fn decor(o: *Obj, w: W, e: *const model.Element) E!void {
    try o.key("fill");
    try emit.fill(w, &e.fill);
    if (!emit.bordersDefault(&e.borders)) {
        try o.key("borders");
        try emit.borders(w, &e.borders);
    }
    if (!emit.radiiZero(e.radii)) {
        try o.key("radii");
        try emit.radii(w, e.radii);
    }
    if (!emit.shadowZero(e.shadow)) {
        try o.key("shadow");
        try emit.shadow(w, e.shadow);
    }
    if (e.locked) {
        try o.key("locked");
        try emit.boolean(w, true);
    }
    if (e.hidden) {
        try o.key("hidden");
        try emit.boolean(w, true);
    }
}

fn table(w: W, t: *const model.Table) E!void {
    var o = try Obj.begin(w);
    try o.key("rows");
    try emit.int(w, t.rows);
    try o.key("cols");
    try emit.int(w, t.cols);
    try o.key("colW");
    var cw = try Arr.begin(w);
    for (t.col_w.items) |v| {
        try cw.next();
        try emit.num(w, v);
    }
    try cw.end();
    try o.key("rowH");
    var rh = try Arr.begin(w);
    for (t.row_h.items) |v| {
        try rh.next();
        try emit.num(w, v);
    }
    try rh.end();
    try o.key("grid");
    try emit.line(w, t.grid);
    try o.key("cells");
    var cells = try Arr.begin(w);
    for (t.cells.items) |*c| {
        try cells.next();
        var co = try Obj.begin(w);
        try textFields(&co, w, &c.text);
        try co.key("fill");
        try emit.color(w, c.fill);
        try co.key("pad");
        try emit.num(w, c.pad);
        try co.key("valign");
        try emit.tag(w, c.valign);
        try co.key("colSpan");
        try emit.int(w, c.col_span);
        try co.key("rowSpan");
        try emit.int(w, c.row_span);
        try co.key("merged");
        try emit.boolean(w, c.merged);
        try co.end();
    }
    try cells.end();
    try o.end();
}

pub fn textRecord(w: W, e: *const model.Element, z: usize) E!void {
    var o = try Obj.begin(w);
    try o.key("id");
    try emit.int(w, e.id);
    try o.key("order");
    try emit.int(w, z);
    try geo(&o, w, e, z);
    try textFields(&o, w, &e.body.text);
    try decor(&o, w, e);
    try o.end();
}

pub fn element(w: W, e: *const model.Element, z: usize) E!void {
    var o = try Obj.begin(w);
    try o.key("id");
    try emit.int(w, e.id);
    try o.key("kind");
    try emit.tag(w, e.kind());
    try geo(&o, w, e, z);
    try decor(&o, w, e);
    switch (e.body) {
        .text => |*t| try textFields(&o, w, t),
        .shape => |k| {
            try o.key("shape");
            try emit.tag(w, k);
        },
        .image => |im| {
            try o.key("image");
            var io = try Obj.begin(w);
            try io.key("asset");
            try emit.str(w, im.asset.slice());
            try io.key("naturalW");
            try emit.num(w, im.natural_w);
            try io.key("naturalH");
            try emit.num(w, im.natural_h);
            try io.key("fit");
            try emit.tag(w, im.fit);
            try io.key("focusX");
            try emit.num(w, im.focus_x);
            try io.key("focusY");
            try emit.num(w, im.focus_y);
            try io.end();
        },
        .svg => |*s| {
            try o.key("svg");
            var so = try Obj.begin(w);
            try so.key("source");
            try emit.str(w, s.source.items);
            try so.key("color");
            try emit.color(w, s.color);
            if (s.strokeSet()) {
                try so.key("strokeWidth");
                try emit.num(w, s.stroke_width);
            }
            try so.end();
        },
        .table => |*t| {
            try o.key("table");
            try table(w, t);
        },
    }
    try o.end();
}

pub fn texts(a: std.mem.Allocator, slide: *const model.Slide) E![]u8 {
    var list = std.ArrayList(u8).init(a);
    errdefer list.deinit();
    const w = list.writer();
    var arr = try Arr.begin(w);
    for (slide.elements.items, 0..) |*e, z| {
        if (e.kind() != .text) continue;
        try arr.next();
        try textRecord(w, e, z);
    }
    try arr.end();
    return list.toOwnedSlice();
}

pub fn skeleton(a: std.mem.Allocator, slide: *const model.Slide) E![]u8 {
    var list = std.ArrayList(u8).init(a);
    errdefer list.deinit();
    const w = list.writer();
    var o = try Obj.begin(w);
    try o.key("bg");
    try emit.background(w, &slide.bg);
    try o.key("next_id");
    try emit.int(w, slide.next_id);
    try o.key("elements");
    var arr = try Arr.begin(w);
    for (slide.elements.items, 0..) |*e, z| {
        try arr.next();
        if (e.kind() == .text) {
            var so = try Obj.begin(w);
            try so.key("slot");
            try emit.int(w, e.id);
            try so.end();
        } else try element(w, e, z);
    }
    try arr.end();
    try o.end();
    return list.toOwnedSlice();
}

pub fn elements(a: std.mem.Allocator, items: []const model.Element) E![]u8 {
    var list = std.ArrayList(u8).init(a);
    errdefer list.deinit();
    const w = list.writer();
    var arr = try Arr.begin(w);
    for (items, 0..) |*e, z| {
        try arr.next();
        try element(w, e, z);
    }
    try arr.end();
    return list.toOwnedSlice();
}

pub fn manifest(a: std.mem.Allocator, deck: *const model.Deck) E![]u8 {
    var list = std.ArrayList(u8).init(a);
    errdefer list.deinit();
    const w = list.writer();
    var o = try Obj.begin(w);
    try o.key("schema");
    try emit.int(w, @as(u32, 1));
    try o.key("id");
    try emit.str(w, deck.id.slice());
    try o.key("title");
    try emit.str(w, deck.title.items);
    try o.key("version");
    try emit.int(w, deck.version);
    try o.key("canvas");
    var c = try Obj.begin(w);
    try c.key("w");
    try emit.num(w, deck.canvas_w);
    try c.key("h");
    try emit.num(w, deck.canvas_h);
    try c.end();
    try o.key("theme");
    var t = try Obj.begin(w);
    try t.key("bg");
    try emit.color(w, deck.theme.bg);
    try t.key("ink");
    try emit.color(w, deck.theme.ink);
    try t.key("font");
    try emit.str(w, deck.theme.font.slice());
    try t.end();
    try o.key("next_slide");
    try emit.int(w, deck.next_slide);
    if (deck.recent_colors.len > 0) {
        try o.key("recent_colors");
        var rc = try Arr.begin(w);
        for (deck.recent_colors.slice()) |col| {
            try rc.next();
            try emit.color(w, col);
        }
        try rc.end();
    }
    try o.key("slides");
    var arr = try Arr.begin(w);
    for (deck.slides.items) |*s| {
        try arr.next();
        var so = try Obj.begin(w);
        try so.key("id");
        try emit.str(w, s.id.slice());
        try so.end();
    }
    try arr.end();
    try o.end();
    return list.toOwnedSlice();
}
