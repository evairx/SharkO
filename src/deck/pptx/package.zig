const std = @import("std");
const model = @import("../model.zig");
const xml = @import("xml.zig");
const zip = @import("zip.zig");
const fonts = @import("fonts.zig");
const Media = @import("media.zig").Media;
const raster = @import("raster.zig");

const Buf = xml.Buf;
const Err = xml.Err;

const rel_base = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/";
const rels_open = xml.decl ++ "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">";
const ct_pres = "application/vnd.openxmlformats-officedocument.presentationml.";

pub const Layout = struct {
    slides: usize,
    emu_w: i64,
    emu_h: i64,
    embedded: fonts.Embedded,

    pub fn themeRid(self: Layout) usize {
        return self.slides + 2;
    }

    pub fn fontRid(self: Layout, file: u32) usize {
        return self.slides + 6 + file;
    }
};

pub fn contentTypes(b: *Buf, lay: Layout, media: *const Media) Err!void {
    try b.raw(xml.decl);
    try b.raw("<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\">");
    try b.raw("<Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/>");
    try b.raw("<Default Extension=\"xml\" ContentType=\"application/xml\"/>");
    for (media.entries.items, 0..) |e, i| {
        const ext = raster.extOf(e.mime);
        var seen = false;
        for (media.entries.items[0..i]) |p| {
            if (std.mem.eql(u8, raster.extOf(p.mime), ext)) seen = true;
        }
        if (seen) continue;
        try b.print("<Default Extension=\"{s}\" ContentType=\"{s}\"/>", .{ ext, raster.mimeText(e.mime) });
    }
    if (lay.embedded.files.len > 0) try b.raw("<Default Extension=\"fntdata\" ContentType=\"application/x-fontdata\"/>");
    try b.raw("<Override PartName=\"/ppt/presentation.xml\" ContentType=\"" ++ ct_pres ++ "presentation.main+xml\"/>");
    try b.raw("<Override PartName=\"/ppt/slideMasters/slideMaster1.xml\" ContentType=\"" ++ ct_pres ++ "slideMaster+xml\"/>");
    try b.raw("<Override PartName=\"/ppt/slideLayouts/slideLayout1.xml\" ContentType=\"" ++ ct_pres ++ "slideLayout+xml\"/>");
    try b.raw("<Override PartName=\"/ppt/theme/theme1.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.theme+xml\"/>");
    try b.raw("<Override PartName=\"/ppt/presProps.xml\" ContentType=\"" ++ ct_pres ++ "presProps+xml\"/>");
    try b.raw("<Override PartName=\"/ppt/viewProps.xml\" ContentType=\"" ++ ct_pres ++ "viewProps+xml\"/>");
    try b.raw("<Override PartName=\"/ppt/tableStyles.xml\" ContentType=\"" ++ ct_pres ++ "tableStyles+xml\"/>");
    try b.raw("<Override PartName=\"/docProps/core.xml\" ContentType=\"application/vnd.openxmlformats-package.core-properties+xml\"/>");
    try b.raw("<Override PartName=\"/docProps/app.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.extended-properties+xml\"/>");
    for (0..lay.slides) |i| {
        try b.print("<Override PartName=\"/ppt/slides/slide{d}.xml\" ContentType=\"" ++ ct_pres ++ "slide+xml\"/>", .{i + 1});
    }
    try b.raw("</Types>");
}

pub fn rootRels(b: *Buf) Err!void {
    try b.raw(rels_open);
    try b.raw("<Relationship Id=\"rId1\" Type=\"" ++ rel_base ++ "officeDocument\" Target=\"ppt/presentation.xml\"/>");
    try b.raw("<Relationship Id=\"rId2\" Type=\"http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties\" Target=\"docProps/core.xml\"/>");
    try b.raw("<Relationship Id=\"rId3\" Type=\"" ++ rel_base ++ "extended-properties\" Target=\"docProps/app.xml\"/>");
    try b.raw("</Relationships>");
}

pub fn presentation(b: *Buf, lay: Layout) Err!void {
    try b.raw(xml.decl);
    try b.raw("<p:presentation " ++ xml.ns_all);
    if (lay.embedded.fonts.len > 0) try b.raw(" embedTrueTypeFonts=\"1\" saveSubsetFonts=\"1\"");
    try b.raw("><p:sldMasterIdLst><p:sldMasterId id=\"2147483648\" r:id=\"rId1\"/></p:sldMasterIdLst><p:sldIdLst>");
    for (0..lay.slides) |i| try b.print("<p:sldId id=\"{d}\" r:id=\"rId{d}\"/>", .{ 256 + i, i + 2 });
    try b.print("</p:sldIdLst><p:sldSz cx=\"{d}\" cy=\"{d}\"", .{ lay.emu_w, lay.emu_h });
    const aspect = @as(f64, @floatFromInt(lay.emu_w)) / @as(f64, @floatFromInt(@max(lay.emu_h, 1)));
    if (@abs(aspect - 16.0 / 9.0) < 0.03) try b.raw(" type=\"screen16x9\"");
    try b.raw("/><p:notesSz cx=\"6858000\" cy=\"9144000\"/>");
    if (lay.embedded.fonts.len > 0) {
        const tags = [4][]const u8{ "p:regular", "p:bold", "p:italic", "p:boldItalic" };
        try b.raw("<p:embeddedFontLst>");
        for (lay.embedded.fonts) |f| {
            try b.raw("<p:embeddedFont><p:font typeface=\"");
            try b.esc(f.typeface);
            try b.raw("\"");
            if (f.panose) |p| {
                try b.raw(" panose=\"");
                for (p) |byte| try b.print("{X:0>2}", .{byte});
                try b.raw("\"");
            }
            try b.print(" pitchFamily=\"{d}\" charset=\"{d}\"/>", .{ f.pitch_family, f.charset });
            for (f.variants, 0..) |v, i| {
                if (v) |file| try b.print("<{s} r:id=\"rId{d}\"/>", .{ tags[i], lay.fontRid(file) });
            }
            try b.raw("</p:embeddedFont>");
        }
        try b.raw("</p:embeddedFontLst>");
    }
    try b.raw("</p:presentation>");
}

pub fn presentationRels(b: *Buf, lay: Layout) Err!void {
    try b.raw(rels_open);
    try b.raw("<Relationship Id=\"rId1\" Type=\"" ++ rel_base ++ "slideMaster\" Target=\"slideMasters/slideMaster1.xml\"/>");
    for (0..lay.slides) |i| {
        try b.print("<Relationship Id=\"rId{d}\" Type=\"" ++ rel_base ++ "slide\" Target=\"slides/slide{d}.xml\"/>", .{ i + 2, i + 1 });
    }
    const t = lay.themeRid();
    try b.print("<Relationship Id=\"rId{d}\" Type=\"" ++ rel_base ++ "theme\" Target=\"theme/theme1.xml\"/>", .{t});
    try b.print("<Relationship Id=\"rId{d}\" Type=\"" ++ rel_base ++ "presProps\" Target=\"presProps.xml\"/>", .{t + 1});
    try b.print("<Relationship Id=\"rId{d}\" Type=\"" ++ rel_base ++ "viewProps\" Target=\"viewProps.xml\"/>", .{t + 2});
    try b.print("<Relationship Id=\"rId{d}\" Type=\"" ++ rel_base ++ "tableStyles\" Target=\"tableStyles.xml\"/>", .{t + 3});
    for (lay.embedded.files, 0..) |_, i| {
        try b.print("<Relationship Id=\"rId{d}\" Type=\"" ++ rel_base ++ "font\" Target=\"fonts/font{d}.fntdata\"/>", .{ lay.fontRid(@intCast(i)), i + 1 });
    }
    try b.raw("</Relationships>");
}

pub fn presProps(b: *Buf) Err!void {
    try b.raw(xml.decl ++ "<p:presentationPr " ++ xml.ns_all ++ "/>");
}

pub fn viewProps(b: *Buf) Err!void {
    try b.raw(xml.decl ++ "<p:viewPr " ++ xml.ns_all ++ "><p:normalViewPr><p:restoredLeft sz=\"15620\"/><p:restoredTop sz=\"94660\"/></p:normalViewPr><p:gridSpacing cx=\"72008\" cy=\"72008\"/></p:viewPr>");
}

pub fn tableStyles(b: *Buf) Err!void {
    try b.raw(xml.decl ++ "<a:tblStyleLst xmlns:a=\"" ++ xml.ns_a ++ "\" def=\"{5C22544A-7EE6-4342-B048-85BDC9FD1C3A}\"/>");
}

pub fn master(b: *Buf) Err!void {
    try b.raw(xml.decl ++ "<p:sldMaster " ++ xml.ns_all ++ "><p:cSld><p:bg><p:bgRef idx=\"1001\"><a:schemeClr val=\"bg1\"/></p:bgRef></p:bg><p:spTree><p:nvGrpSpPr><p:cNvPr id=\"1\" name=\"\"/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr/></p:spTree></p:cSld>");
    try b.raw("<p:clrMap bg1=\"lt1\" tx1=\"dk1\" bg2=\"lt2\" tx2=\"dk2\" accent1=\"accent1\" accent2=\"accent2\" accent3=\"accent3\" accent4=\"accent4\" accent5=\"accent5\" accent6=\"accent6\" hlink=\"hlink\" folHlink=\"folHlink\"/>");
    try b.raw("<p:sldLayoutIdLst><p:sldLayoutId id=\"2147483649\" r:id=\"rId1\"/></p:sldLayoutIdLst></p:sldMaster>");
}

pub fn masterRels(b: *Buf) Err!void {
    try b.raw(rels_open);
    try b.raw("<Relationship Id=\"rId1\" Type=\"" ++ rel_base ++ "slideLayout\" Target=\"../slideLayouts/slideLayout1.xml\"/>");
    try b.raw("<Relationship Id=\"rId2\" Type=\"" ++ rel_base ++ "theme\" Target=\"../theme/theme1.xml\"/>");
    try b.raw("</Relationships>");
}

pub fn layout(b: *Buf) Err!void {
    try b.raw(xml.decl ++ "<p:sldLayout " ++ xml.ns_all ++ " type=\"blank\" preserve=\"1\"><p:cSld name=\"Blank\"><p:spTree><p:nvGrpSpPr><p:cNvPr id=\"1\" name=\"\"/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr/></p:spTree></p:cSld><p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sldLayout>");
}

pub fn layoutRels(b: *Buf) Err!void {
    try b.raw(rels_open);
    try b.raw("<Relationship Id=\"rId1\" Type=\"" ++ rel_base ++ "slideMaster\" Target=\"../slideMasters/slideMaster1.xml\"/>");
    try b.raw("</Relationships>");
}

pub fn theme(b: *Buf, deck: *const model.Deck) Err!void {
    const face = if (deck.theme.font.len > 0) deck.theme.font.slice() else "Arial";
    try b.raw(xml.decl ++ "<a:theme xmlns:a=\"" ++ xml.ns_a ++ "\" name=\"Golayout\"><a:themeElements><a:clrScheme name=\"Golayout\">");
    try b.raw("<a:dk1><a:sysClr val=\"windowText\" lastClr=\"000000\"/></a:dk1><a:lt1><a:sysClr val=\"window\" lastClr=\"FFFFFF\"/></a:lt1>");
    var hex: [6]u8 = undefined;
    try b.print("<a:dk2><a:srgbClr val=\"{s}\"/></a:dk2>", .{model.argbToRgbHex(deck.theme.ink, &hex)});
    try b.print("<a:lt2><a:srgbClr val=\"{s}\"/></a:lt2>", .{model.argbToRgbHex(deck.theme.bg, &hex)});
    try b.raw("<a:accent1><a:srgbClr val=\"2563EB\"/></a:accent1><a:accent2><a:srgbClr val=\"10B981\"/></a:accent2><a:accent3><a:srgbClr val=\"F59E0B\"/></a:accent3>");
    try b.raw("<a:accent4><a:srgbClr val=\"EF4444\"/></a:accent4><a:accent5><a:srgbClr val=\"8B5CF6\"/></a:accent5><a:accent6><a:srgbClr val=\"06B6D4\"/></a:accent6>");
    try b.raw("<a:hlink><a:srgbClr val=\"2563EB\"/></a:hlink><a:folHlink><a:srgbClr val=\"7C3AED\"/></a:folHlink></a:clrScheme><a:fontScheme name=\"Golayout\">");
    inline for (.{ "majorFont", "minorFont" }) |tag| {
        try b.raw("<a:" ++ tag ++ "><a:latin typeface=\"");
        try b.esc(face);
        try b.raw("\"/><a:ea typeface=\"\"/><a:cs typeface=\"\"/></a:" ++ tag ++ ">");
    }
    try b.raw("</a:fontScheme><a:fmtScheme name=\"Golayout\">");
    const phclr = "<a:solidFill><a:schemeClr val=\"phClr\"/></a:solidFill>";
    try b.raw("<a:fillStyleLst>" ++ phclr ++ phclr ++ phclr ++ "</a:fillStyleLst><a:lnStyleLst>");
    inline for (.{ "6350", "12700", "19050" }) |w| try b.raw("<a:ln w=\"" ++ w ++ "\">" ++ phclr ++ "</a:ln>");
    const fx = "<a:effectStyle><a:effectLst/></a:effectStyle>";
    try b.raw("</a:lnStyleLst><a:effectStyleLst>" ++ fx ++ fx ++ fx ++ "</a:effectStyleLst>");
    try b.raw("<a:bgFillStyleLst>" ++ phclr ++ phclr ++ phclr ++ "</a:bgFillStyleLst></a:fmtScheme></a:themeElements></a:theme>");
}

fn iso(b: *Buf, c: zip.Civil) Err!void {
    try b.print("{d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}Z", .{ c.year, c.month, c.day, c.hour, c.minute, c.second });
}

pub fn core(b: *Buf, deck: *const model.Deck, unix_s: i64) Err!void {
    const c = zip.civil(unix_s);
    try b.raw(xml.decl ++ "<cp:coreProperties xmlns:cp=\"http://schemas.openxmlformats.org/package/2006/metadata/core-properties\" xmlns:dc=\"http://purl.org/dc/elements/1.1/\" xmlns:dcterms=\"http://purl.org/dc/terms/\" xmlns:xsi=\"http://www.w3.org/2001/XMLSchema-instance\"><dc:title>");
    try b.esc(if (deck.title.items.len > 0) deck.title.items else "Presentación");
    try b.raw("</dc:title><dc:creator>Golayout</dc:creator><cp:lastModifiedBy>Golayout</cp:lastModifiedBy><dcterms:created xsi:type=\"dcterms:W3CDTF\">");
    try iso(b, c);
    try b.raw("</dcterms:created><dcterms:modified xsi:type=\"dcterms:W3CDTF\">");
    try iso(b, c);
    try b.raw("</dcterms:modified></cp:coreProperties>");
}

pub fn app(b: *Buf, slides: usize) Err!void {
    try b.raw(xml.decl ++ "<Properties xmlns=\"http://schemas.openxmlformats.org/officeDocument/2006/extended-properties\" xmlns:vt=\"http://schemas.openxmlformats.org/officeDocument/2006/docPropsVTypes\"><Application>Golayout</Application>");
    try b.print("<Slides>{d}</Slides><ScaleCrop>false</ScaleCrop><LinksUpToDate>false</LinksUpToDate><SharedDoc>false</SharedDoc><HyperlinksChanged>false</HyperlinksChanged><AppVersion>16.0000</AppVersion></Properties>", .{slides});
}
