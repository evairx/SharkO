const std = @import("std");
const color_impl = @import("color.zig");
const values = @import("values.zig");
const box = @import("box.zig");
const tailwind = @import("../tailwind.zig");
const applyEdges = box.applyEdges;
const applyInset = box.applyInset;
const parseZToken = box.parseZToken;
const parseScale = box.parseScale;
const applyRadius = box.applyRadius;
const parseBorderToken = box.parseBorderToken;
const parseBorderLeftToken = box.parseBorderLeftToken;
const parseAspectRatio = box.parseAspectRatio;
const parseOutlineToken = box.parseOutlineToken;
const parseFontSizeInfo = values.parseFontSizeInfo;
const parseLineHeight = values.parseLineHeight;
const parseSpacing = values.parseSpacing;
const parseDim = values.parseDim;
const parseColor = color_impl.parseColor;
const parseHexBytes = color_impl.parseHexBytes;
const CursorKind = tailwind.CursorKind;
const ParsedStyle = tailwind.ParsedStyle;

pub fn applyBaseToken(ps: *ParsedStyle, tok: []const u8) bool {
    if (parseAspectRatio(tok)) |ratio| {
        ps.aspect_ratio = ratio;
        return true;
    }
    if (std.mem.eql(u8, tok, "shadow-2xl")) {
        ps.shadow_2xl = true;
        return true;
    }

    if (std.mem.eql(u8, tok, "block")) {
        ps.display = .block;
        return true;
    }
    if (std.mem.eql(u8, tok, "inline") or std.mem.eql(u8, tok, "inline-block")) {
        ps.display = .@"inline";
        return true;
    }
    if (std.mem.eql(u8, tok, "flex") or std.mem.eql(u8, tok, "inline-flex")) {
        ps.display = .flex;
        return true;
    }
    if (std.mem.eql(u8, tok, "hidden")) {
        ps.display = .none;
        return true;
    }
    if (std.mem.eql(u8, tok, "flex-col")) {
        ps.direction = .column;
        return true;
    }
    if (std.mem.eql(u8, tok, "flex-row")) {
        ps.direction = .row;
        return true;
    }
    if (std.mem.eql(u8, tok, "flex-wrap")) {
        ps.wrap = true;
        return true;
    }
    if (std.mem.eql(u8, tok, "flex-nowrap")) {
        ps.wrap = false;
        return true;
    }

    if (std.mem.eql(u8, tok, "flex-1")) {
        ps.flex_grow = 1;
        ps.flex_shrink = 1;
        ps.flex_basis = .{ .pct = 0 };
        return true;
    }
    if (std.mem.eql(u8, tok, "flex-auto")) {
        ps.flex_grow = 1;
        ps.flex_shrink = 1;
        ps.flex_basis = .auto;
        return true;
    }
    if (std.mem.eql(u8, tok, "flex-initial")) {
        ps.flex_grow = 0;
        ps.flex_shrink = 1;
        ps.flex_basis = .auto;
        return true;
    }
    if (std.mem.eql(u8, tok, "flex-none")) {
        ps.flex_grow = 0;
        ps.flex_shrink = 0;
        ps.flex_basis = .auto;
        return true;
    }
    if (std.mem.eql(u8, tok, "grow") or std.mem.eql(u8, tok, "flex-grow")) {
        ps.flex_grow = 1;
        return true;
    }
    if (std.mem.eql(u8, tok, "grow-0") or std.mem.eql(u8, tok, "flex-grow-0")) {
        ps.flex_grow = 0;
        return true;
    }
    if (std.mem.startsWith(u8, tok, "grow-")) {
        if (std.fmt.parseFloat(f32, tok[5..])) |v| {
            ps.flex_grow = v;
            return true;
        } else |_| {}
    }
    if (std.mem.eql(u8, tok, "shrink") or std.mem.eql(u8, tok, "flex-shrink")) {
        ps.flex_shrink = 1;
        return true;
    }
    if (std.mem.eql(u8, tok, "shrink-0") or std.mem.eql(u8, tok, "flex-shrink-0")) {
        ps.flex_shrink = 0;
        return true;
    }
    if (std.mem.startsWith(u8, tok, "shrink-")) {
        if (std.fmt.parseFloat(f32, tok[7..])) |v| {
            ps.flex_shrink = v;
            return true;
        } else |_| {}
    }
    if (std.mem.startsWith(u8, tok, "basis-")) {
        if (parseDim(tok[6..], false)) |d| {
            ps.flex_basis = d;
            return true;
        }
        return false;
    }

    if (std.mem.eql(u8, tok, "resize-none") or
        std.mem.eql(u8, tok, "box-border") or
        std.mem.startsWith(u8, tok, "[scrollbar-width:"))
    {
        return true;
    }

    if (std.mem.startsWith(u8, tok, "[scrollbar-color:") and tok[tok.len - 1] == ']') {
        const inner = tok["[scrollbar-color:".len .. tok.len - 1];
        const thumb_str = if (std.mem.indexOfScalar(u8, inner, '_')) |sep| inner[0..sep] else inner;
        if (thumb_str.len >= 4 and thumb_str[0] == '#') {
            if (parseHexBytes(thumb_str[1..])) |c| {
                ps.scrollbar_color = c;
                return true;
            }
        }
        return true;
    }

    if (std.mem.startsWith(u8, tok, "leading-")) {
        if (parseLineHeight(tok["leading-".len..])) |lh| {
            ps.line_height = lh;
            return true;
        }
        return false;
    }

    if (std.mem.eql(u8, tok, "justify-start")) {
        ps.justify = .start;
        return true;
    }
    if (std.mem.eql(u8, tok, "justify-end")) {
        ps.justify = .end;
        return true;
    }
    if (std.mem.eql(u8, tok, "justify-center")) {
        ps.justify = .center;
        return true;
    }
    if (std.mem.eql(u8, tok, "justify-between")) {
        ps.justify = .space_between;
        return true;
    }
    if (std.mem.eql(u8, tok, "justify-around")) {
        ps.justify = .space_around;
        return true;
    }
    if (std.mem.eql(u8, tok, "justify-evenly")) {
        ps.justify = .space_evenly;
        return true;
    }
    if (std.mem.eql(u8, tok, "items-start")) {
        ps.align_items = .start;
        return true;
    }
    if (std.mem.eql(u8, tok, "items-end")) {
        ps.align_items = .end;
        return true;
    }
    if (std.mem.eql(u8, tok, "items-center")) {
        ps.align_items = .center;
        return true;
    }
    if (std.mem.eql(u8, tok, "items-stretch")) {
        ps.align_items = .stretch;
        return true;
    }
    if (std.mem.eql(u8, tok, "self-start")) {
        ps.align_self = .start;
        return true;
    }
    if (std.mem.eql(u8, tok, "self-end")) {
        ps.align_self = .end;
        return true;
    }
    if (std.mem.eql(u8, tok, "self-center")) {
        ps.align_self = .center;
        return true;
    }
    if (std.mem.eql(u8, tok, "self-stretch")) {
        ps.align_self = .stretch;
        return true;
    }

    if (std.mem.eql(u8, tok, "static")) {
        ps.position = .static;
        return true;
    }
    if (std.mem.eql(u8, tok, "relative")) {
        ps.position = .relative;
        return true;
    }
    if (std.mem.eql(u8, tok, "absolute")) {
        ps.position = .absolute;
        return true;
    }
    if (std.mem.eql(u8, tok, "fixed")) {
        ps.position = .fixed;
        return true;
    }
    if (std.mem.eql(u8, tok, "sticky")) {
        ps.position = .sticky;
        return true;
    }

    if (parseCursor(tok)) |cur| {
        ps.cursor = cur;
        return true;
    }

    if (std.mem.startsWith(u8, tok, "w-")) {
        if (parseDim(tok[2..], false)) |d| {
            ps.width = d;
            return true;
        }
        return false;
    }
    if (std.mem.startsWith(u8, tok, "h-")) {
        if (parseDim(tok[2..], true)) |d| {
            ps.height = d;
            return true;
        }
        return false;
    }
    if (std.mem.startsWith(u8, tok, "size-")) {
        const rest = tok[5..];
        const dw = parseDim(rest, false) orelse return false;
        const dh = parseDim(rest, true) orelse return false;
        ps.width = dw;
        ps.height = dh;
        return true;
    }
    if (std.mem.startsWith(u8, tok, "min-w-")) {
        if (parseDim(tok[6..], false)) |d| {
            ps.min_width = d;
            return true;
        }
        return false;
    }
    if (std.mem.startsWith(u8, tok, "min-h-")) {
        if (parseDim(tok[6..], true)) |d| {
            ps.min_height = d;
            return true;
        }
        return false;
    }
    if (std.mem.startsWith(u8, tok, "max-w-")) {
        const rest = tok[6..];
        if (std.mem.eql(u8, rest, "none")) {
            ps.max_width = null;
            return true;
        }
        if (parseDim(rest, false)) |d| {
            ps.max_width = d;
            return true;
        }
        return false;
    }
    if (std.mem.startsWith(u8, tok, "max-h-")) {
        const rest = tok[6..];
        if (std.mem.eql(u8, rest, "none")) {
            ps.max_height = null;
            return true;
        }
        if (parseDim(rest, true)) |d| {
            ps.max_height = d;
            return true;
        }
        return false;
    }

    if (applyEdges(tok, 'p', &ps.padding, &ps.has_padding)) return true;

    if (applyEdges(tok, 'm', &ps.margin, &ps.has_margin)) return true;

    if (std.mem.startsWith(u8, tok, "gap-")) {
        if (parseSpacing(tok[4..])) |g| {
            ps.gap = g;
            return true;
        }
        return false;
    }

    if (applyInset(ps, tok)) return true;

    if (parseZToken(tok)) |zv| {
        ps.has_z = true;
        ps.z = zv;
        return true;
    }

    if (std.mem.startsWith(u8, tok, "bg-")) {
        if (parseColor(tok[3..])) |c| {
            ps.bg = c;
            return true;
        }
        return false;
    }

    if (std.mem.startsWith(u8, tok, "text-")) {
        const rest = tok[5..];
        if (parseFontSizeInfo(rest)) |fs| {
            if (fs.arbitrary or !ps.font_size_arbitrary) {
                ps.font_size = fs.px;
                if (fs.arbitrary) ps.font_size_arbitrary = true;
            }
            return true;
        }
        if (parseColor(rest)) |c| {
            ps.color = c;
            return true;
        }
        return false;
    }

    if (std.mem.startsWith(u8, tok, "scale-")) {
        if (parseScale(tok[6..])) |sc| {
            ps.scale = sc;
            return true;
        }
        return false;
    }

    if (std.mem.startsWith(u8, tok, "rounded")) {
        if (applyRadius(&ps.radius, tok)) {
            ps.has_radius = true;
            return true;
        }
        return false;
    }

    if (parseBorderLeftToken(tok, &ps.border_left_width)) return true;
    if (parseBorderToken(tok, &ps.border_width, &ps.border_color)) return true;
    if (parseOutlineToken(tok, &ps.outline_width, &ps.outline_color)) return true;

    return false;
}

pub fn parseCursor(tok: []const u8) ?CursorKind {
    if (std.mem.eql(u8, tok, "cursor-pointer")) return .pointer;
    if (std.mem.eql(u8, tok, "cursor-grab")) return .grab;
    if (std.mem.eql(u8, tok, "cursor-grabbing")) return .grabbing;
    if (std.mem.eql(u8, tok, "cursor-default")) return .default;
    return null;
}
