const std = @import("std");
const model = @import("../model.zig");
const xml = @import("xml.zig");
const paint = @import("paint.zig");
const shapes = @import("shapes.zig");
const builder = @import("builder.zig");
const Ctx = @import("ctx.zig").Ctx;

const Err = xml.Err;

pub const Built = struct {
    xml: []const u8,
    rels: []const u8,
};

fn background(s: *builder.Builder, b: *xml.Buf, slide: *const model.Slide) Err!void {
    const ctx = s.ctx;
    switch (ctx.deck.background(slide)) {
        .gradient => |g| try paint.fill(b, .{ .gradient = g }, 1),
        .image => |name| {
            if (ctx.assets) |assets| {
                if (assets.get(assets.ctx, name.slice())) |bytes| {
                    if (try ctx.media.add(bytes)) |mi| {
                        const rid = try s.rels.image(mi);
                        try b.print("<a:blipFill><a:blip r:embed=\"{s}\"/><a:stretch><a:fillRect/></a:stretch></a:blipFill>", .{rid});
                        return;
                    }
                }
            }
            try xml.solidFill(b, ctx.deck.theme.bg, 1);
        },
        .solid => |c| try xml.solidFill(b, c, 1),
        .theme => try xml.solidFill(b, ctx.deck.theme.bg, 1),
    }
}

pub fn build(ctx: *const Ctx, slide: *const model.Slide) Err!Built {
    var s = builder.Builder.init(ctx);
    for (slide.elements.items) |*el| {
        s.hidden = el.hidden;
        try shapes.emit(&s, el);
    }
    var bg = xml.Buf.init(ctx.a);
    try background(&s, &bg, slide);
    var out = xml.Buf.init(ctx.a);
    try out.raw(xml.decl);
    try out.raw("<p:sld " ++ xml.ns_all ++ "><p:cSld><p:bg><p:bgPr>");
    try out.raw(bg.bytes());
    try out.raw("<a:effectLst/></p:bgPr></p:bg><p:spTree><p:nvGrpSpPr><p:cNvPr id=\"1\" name=\"\"/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr/>");
    try out.raw(s.nodes.bytes());
    try out.raw("</p:spTree></p:cSld><p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sld>");
    var rels = xml.Buf.init(ctx.a);
    try s.rels.write(&rels, ctx.media);
    return .{ .xml = out.bytes(), .rels = rels.bytes() };
}
