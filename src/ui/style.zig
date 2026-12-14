//! Length parsing and the Style union.
//!
//! Zig has no `any` or closures, so where golayout used `func(*props)` the
//! Style type is a tagged union applied by `apply`. Element methods wrap the
//! Style constructors below.
const std = @import("std");
const layout = @import("../layout.zig");
const gpu = @import("../renderer.zig");
const color = @import("color.zig");

pub const Pos = struct { x: f32 = 0, y: f32 = 0 };
pub const Border = struct { width: f32 = 0, color: color.Rgba = .{ .r = 0, .g = 0, .b = 0, .a = 0 } };
pub const Outline = struct { width: f32 = 0, color: color.Rgba = .{ .r = 0, .g = 0, .b = 0, .a = 0 } };
pub const Shadow = struct {
    offset_x: f32 = 0,
    offset_y: f32 = 0,
    blur: f32 = 0,
    spread: f32 = 0,
    color: color.Rgba = .{ .r = 0, .g = 0, .b = 0, .a = 0 },
};
pub const Glass = struct {
    blur: f32 = 16,
    specular: f32 = 1.0,
};
pub const LineHeight = struct {
    kind: enum { normal, mult, px } = .normal,
    v: f32 = 0,

    pub fn eql(a: LineHeight, b: LineHeight) bool {
        return a.kind == b.kind and (a.kind == .normal or a.v == b.v);
    }
};

pub const root_font_size: f32 = 16;

pub const Unit = enum { auto, px, pct, vw, vh };

/// A width/height written the way the user wrote it.
pub const Dim = struct {
    unit: Unit = .auto,
    v: f32 = 0,
    offset: f32 = 0,

    pub fn viewport(self: Dim) bool {
        return self.unit == .vw or self.unit == .vh;
    }

    pub fn offsetPx(self: Dim, px: f32) Dim {
        var out = self;
        out.offset += px;
        return out;
    }

    /// Resolves against the current window logical size.
    pub fn resolve(self: Dim, view_w: f32, view_h: f32) layout.Dim {
        return switch (self.unit) {
            .px => .{ .unit = .px, .v = self.v + self.offset },
            .pct => .{ .unit = .percent, .v = self.v },
            .vw => .{ .unit = .px, .v = self.v * view_w / 100 + self.offset },
            .vh => .{ .unit = .px, .v = self.v * view_h / 100 + self.offset },
            .auto => .{},
        };
    }
};

pub const ParseError = error{ InvalidValue, InvalidUnit };

fn isSpace(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\n' or c == '\r';
}

pub fn hasSpaceOrTab(s: []const u8) bool {
    for (s) |c| if (c == ' ' or c == '\t') return true;
    return false;
}

/// Splits on ASCII whitespace and returns the i-th field.
pub const Fields = struct {
    s: []const u8,
    i: usize = 0,
    pub fn next(self: *Fields) ?[]const u8 {
        const n = self.s.len;
        var j = self.i;
        while (j < n and isSpace(self.s[j])) j += 1;
        const start = j;
        while (j < n and !isSpace(self.s[j])) j += 1;
        self.i = j;
        if (j == start) return null;
        return self.s[start..j];
    }
};

fn parseUnit(s_in: []const u8) ParseError!Dim {
    const s = std.mem.trim(u8, s_in, " \t\r\n");
    const units = [_]struct { suffix: []const u8, unit: Unit, mul: f32 }{
        .{ .suffix = "px", .unit = .px, .mul = 1 },
        .{ .suffix = "rem", .unit = .px, .mul = root_font_size },
        .{ .suffix = "%", .unit = .pct, .mul = 1 },
        .{ .suffix = "dvh", .unit = .vh, .mul = 1 },
        .{ .suffix = "svh", .unit = .vh, .mul = 1 },
        .{ .suffix = "lvh", .unit = .vh, .mul = 1 },
        .{ .suffix = "vh", .unit = .vh, .mul = 1 },
        .{ .suffix = "dvw", .unit = .vw, .mul = 1 },
        .{ .suffix = "svw", .unit = .vw, .mul = 1 },
        .{ .suffix = "lvw", .unit = .vw, .mul = 1 },
        .{ .suffix = "vw", .unit = .vw, .mul = 1 },
    };
    for (units) |u| {
        if (std.mem.endsWith(u8, s, u.suffix)) {
            const n = std.fmt.parseFloat(f32, s[0 .. s.len - u.suffix.len]) catch return ParseError.InvalidValue;
            return .{ .unit = u.unit, .v = n * u.mul };
        }
    }
    return ParseError.InvalidUnit;
}

pub fn parseDimInt(v: i32) Dim {
    return .{ .unit = .px, .v = @floatFromInt(v) };
}
pub fn parseDimFloat(v: f32) Dim {
    return .{ .unit = .px, .v = v };
}
pub fn parseDimStr(s: []const u8) ParseError!Dim {
    const t = std.mem.trim(u8, s, " \t\r\n");
    if (t.len == 0) return .{};
    return parseUnit(t);
}

/// Reads a px/rem length (no % or viewport units). Used for padding, margin,
/// gap and radii.
pub fn parseSpaceInt(v: i32) f32 {
    return @floatFromInt(v);
}
pub fn parseSpaceFloat(v: f32) f32 {
    return v;
}
pub fn parseSpaceStr(s: []const u8) ParseError!f32 {
    const d = try parseUnit(s);
    if (d.unit != .px) return ParseError.InvalidUnit;
    return d.v;
}

pub fn parseFontSizeInt(v: i32) f32 {
    return @floatFromInt(v);
}
pub fn parseFontSizeFloat(v: f32) f32 {
    return v;
}
pub fn parseFontSizeStr(s: []const u8) ParseError!f32 {
    const d = try parseUnit(s);
    if (d.unit != .px) return ParseError.InvalidUnit;
    if (d.v <= 0) return ParseError.InvalidValue;
    return d.v;
}

/// CSS shorthand: 1 value all sides, 2 vertical/horizontal, 3 top/horiz/bottom,
/// 4 top/right/bottom/left.
pub fn edges4(v: [4]f32) layout.Edges {
    return .{ .top = v[0], .right = v[1], .bottom = v[2], .left = v[3] };
}
pub fn edges1(v: f32) layout.Edges {
    return .{ .top = v, .right = v, .bottom = v, .left = v };
}
pub fn edges2(vert: f32, horiz: f32) layout.Edges {
    return .{ .top = vert, .right = horiz, .bottom = vert, .left = horiz };
}

/// A style property. Options carry their payloads.
pub const Style = union(enum) {
    bg: color.Rgba,
    color: color.Rgba,
    placeholder_color: color.Rgba,
    scrollbar_color: color.Rgba,
    font_size: f32,
    /// Font weight, 400, 700 or 900; 0 inherits the parent's.
    font_weight: u16,
    line_height: LineHeight,
    scale: f32,
    /// Opacity of the element and everything inside it, 0..1 (boxes, shadows, text, images).
    opacity: f32,
    padding: layout.Edges,
    margin: layout.Edges,
    gap: f32,
    display: layout.Display,
    position: layout.Position,
    top: f32,
    right: f32,
    bottom: f32,
    left: f32,
    inset: f32,
    direction: layout.Direction,
    justify: layout.Align,
    align_items: layout.Align,
    align_self: layout.Align,
    wrap: bool,
    flex_grow: f32,
    flex_shrink: f32,
    flex_basis: Dim,
    width: Dim,
    height: Dim,
    min_width: Dim,
    min_height: Dim,
    max_width: Dim,
    max_height: Dim,
    aspect_ratio: f32,
    radius: gpu.Radii,
    border: Border,
    border_left: Border,
    shadow: Shadow,
    glass: Glass,
    outline: Outline,
    pos: Pos,
    cursor: gpu.Cursor,
    pointer: bool,
    z: ?i32,
};

pub const Props = struct {
    display: layout.Display = .block,
    position: layout.Position = .static,
    insets: layout.Insets = .{},
    direction: layout.Direction = .row,
    justify: layout.Align = .default,
    align_items: layout.Align = .default,
    align_self: layout.Align = .default,
    wrap: bool = false,
    flex_grow: f32 = 0,
    flex_shrink: f32 = 1,
    flex_basis: Dim = .{},
    color: ?color.Rgba = null,
    placeholder_color: ?color.Rgba = null,
    scrollbar_color: ?color.Rgba = null,
    font_size: f32 = 0,
    font_weight: u16 = 0,
    line_height: LineHeight = .{},
    bg: color.Rgba = .{ .r = 0, .g = 0, .b = 0, .a = 0 },
    radius: gpu.Radii = .{},
    border: Border = .{},
    border_left: Border = .{},
    shadow: ?Shadow = null,
    glass: ?Glass = null,
    outline: Outline = .{},
    scale: f32 = 1,
    opacity: f32 = 1,
    padding: layout.Edges = .{},
    margin: layout.Edges = .{},
    gap: f32 = 0,
    width: Dim = .{},
    height: Dim = .{},
    min_width: Dim = .{},
    min_height: Dim = .{},
    max_width: Dim = .{},
    max_height: Dim = .{},
    aspect_ratio: f32 = 0,
    cursor: gpu.Cursor = .default,
    has_z: bool = false,
    z: i32 = 0,
};

pub fn apply(p: *Props, s: Style) void {
    switch (s) {
        .bg => |c| p.bg = c,
        .color => |c| p.color = c,
        .placeholder_color => |c| p.placeholder_color = c,
        .scrollbar_color => |c| p.scrollbar_color = c,
        .font_size => |v| p.font_size = v,
        .font_weight => |v| p.font_weight = v,
        .line_height => |lh| p.line_height = lh,
        .scale => |v| p.scale = v,
        .opacity => |v| p.opacity = std.math.clamp(v, 0, 1),
        .padding => |e| p.padding = e,
        .margin => |e| p.margin = e,
        .gap => |g| p.gap = g,
        .display => |d| p.display = d,
        .position => |pos| p.position = pos,
        .top => |v| p.insets.top = layout.Opt.some(v),
        .right => |v| p.insets.right = layout.Opt.some(v),
        .bottom => |v| p.insets.bottom = layout.Opt.some(v),
        .left => |v| p.insets.left = layout.Opt.some(v),
        .inset => |v| {
            p.insets.top = layout.Opt.some(v);
            p.insets.right = layout.Opt.some(v);
            p.insets.bottom = layout.Opt.some(v);
            p.insets.left = layout.Opt.some(v);
        },
        .direction => |d| p.direction = d,
        .justify => |j| p.justify = j,
        .align_items => |a| p.align_items = a,
        .align_self => |a| p.align_self = a,
        .wrap => |b| p.wrap = b,
        .flex_grow => |v| p.flex_grow = v,
        .flex_shrink => |v| p.flex_shrink = v,
        .flex_basis => |d| p.flex_basis = d,
        .width => |d| p.width = d,
        .height => |d| p.height = d,
        .min_width => |d| p.min_width = d,
        .min_height => |d| p.min_height = d,
        .max_width => |d| p.max_width = d,
        .max_height => |d| p.max_height = d,
        .aspect_ratio => |r| p.aspect_ratio = r,
        .radius => |r| p.radius = r,
        .border => |b| p.border = b,
        .border_left => |b| p.border_left = b,
        .shadow => |shadow| p.shadow = shadow,
        .glass => |glass| p.glass = glass,
        .outline => |o| p.outline = o,
        .pos => |pt| {
            if (p.position == .static) p.position = .absolute;
            p.insets.left = layout.Opt.some(pt.x);
            p.insets.top = layout.Opt.some(pt.y);
        },
        .cursor => |c| p.cursor = c,
        .pointer => |b| p.cursor = if (b) .pointer else .default,
        .z => |z| {
            p.has_z = z != null;
            p.z = z orelse 0;
        },
    }
}

// ---- constructors used by the element methods ----

pub fn bgInt(hex: u32) !Style {
    const r: f32 = @floatFromInt((hex >> 16) & 0xFF);
    const g: f32 = @floatFromInt((hex >> 8) & 0xFF);
    const b: f32 = @floatFromInt(hex & 0xFF);
    const a: f32 = @floatFromInt((hex >> 24) & 0xFF);
    return .{ .bg = .{ .r = r / 255, .g = g / 255, .b = b / 255, .a = if (a == 0) 1 else a / 255 } };
}
