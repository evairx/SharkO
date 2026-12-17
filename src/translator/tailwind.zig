const std = @import("std");
const color_impl = @import("tailwind/color.zig");
const values = @import("tailwind/values.zig");
const box = @import("tailwind/box.zig");
const base_token = @import("tailwind/base_token.zig");

pub const ColorVal = struct {
    r: u8,
    g: u8,
    b: u8,
    a: u8 = 255,

    pub fn fromHex24(hex: u24) ColorVal {
        return .{
            .r = @intCast((hex >> 16) & 0xFF),
            .g = @intCast((hex >> 8) & 0xFF),
            .b = @intCast(hex & 0xFF),
            .a = 255,
        };
    }

    pub fn toHex24(self: ColorVal) u24 {
        return (@as(u24, self.r) << 16) | (@as(u24, self.g) << 8) | @as(u24, self.b);
    }

    pub fn toHex32(self: ColorVal) u32 {
        return (@as(u32, self.a) << 24) | @as(u32, self.toHex24());
    }
};

pub const DimVal = union(enum) {
    auto,
    px: f32,
    pct: f32,
    rem: f32,
    vw: f32,
    vh: f32,
    vh_offset: struct { percent: f32, px: f32 },
};

pub const DisplayKind = enum { block, flex, none, @"inline" };
pub const DirectionKind = enum { row, column };
pub const AlignKind = enum { start, end, center, stretch, space_between, space_around, space_evenly };
pub const PositionKind = enum { static, relative, absolute, fixed, sticky };
pub const CursorKind = enum { default, pointer, grab, grabbing };

pub const EdgesVal = struct {
    top: f32 = 0,
    right: f32 = 0,
    bottom: f32 = 0,
    left: f32 = 0,
};

pub const RadiiVal = struct {
    tl: f32 = 0,
    tr: f32 = 0,
    br: f32 = 0,
    bl: f32 = 0,
};

pub const LineHeightVal = union(enum) {
    mult: f32,
    px: f32,
};

pub const StateStyle = union(enum) {
    bg: ColorVal,
    color: ColorVal,
    font_size: f32,
    scale: f32,
    radius: RadiiVal,
    border: struct { width: f32, color: ColorVal },
    outline: struct { width: f32, color: ColorVal },
    width: DimVal,
    height: DimVal,
    gap: f32,
    z: ?i32,
    cursor: CursorKind,
    display: DisplayKind,
};

pub const ParsedStyle = struct {
    a: std.mem.Allocator,

    display: ?DisplayKind = null,
    direction: ?DirectionKind = null,
    wrap: ?bool = null,
    justify: ?AlignKind = null,
    align_items: ?AlignKind = null,
    align_self: ?AlignKind = null,

    flex_grow: ?f32 = null,
    flex_shrink: ?f32 = null,
    flex_basis: ?DimVal = null,

    width: ?DimVal = null,
    height: ?DimVal = null,
    min_width: ?DimVal = null,
    min_height: ?DimVal = null,
    max_width: ?DimVal = null,
    max_height: ?DimVal = null,
    aspect_ratio: ?f32 = null,

    has_padding: bool = false,
    padding: EdgesVal = .{},
    has_margin: bool = false,
    margin: EdgesVal = .{},
    gap: ?f32 = null,

    position: ?PositionKind = null,
    top: ?f32 = null,
    right: ?f32 = null,
    bottom: ?f32 = null,
    left: ?f32 = null,

    has_z: bool = false,
    z: ?i32 = null,

    bg: ?ColorVal = null,
    color: ?ColorVal = null,
    placeholder_color: ?ColorVal = null,
    scrollbar_color: ?ColorVal = null,
    font_size: ?f32 = null,
    font_size_arbitrary: bool = false,
    line_height: ?LineHeightVal = null,
    scale: ?f32 = null,
    shadow_2xl: bool = false,

    has_radius: bool = false,
    radius: RadiiVal = .{},

    border_width: ?f32 = null,
    border_left_width: ?f32 = null,
    border_color: ?ColorVal = null,
    outline_width: ?f32 = null,
    outline_color: ?ColorVal = null,
    cursor: ?CursorKind = null,

    hover: std.ArrayListUnmanaged(StateStyle) = .{},
    focus: std.ArrayListUnmanaged(StateStyle) = .{},
    focus_within: std.ArrayListUnmanaged(StateStyle) = .{},
    active: std.ArrayListUnmanaged(StateStyle) = .{},
    ignored: std.ArrayListUnmanaged([]const u8) = .{},

    pub fn init(a: std.mem.Allocator) ParsedStyle {
        return .{ .a = a };
    }

    pub fn deinit(self: *ParsedStyle) void {
        self.hover.deinit(self.a);
        self.focus.deinit(self.a);
        self.focus_within.deinit(self.a);
        self.active.deinit(self.a);
        self.ignored.deinit(self.a);
        self.* = undefined;
    }

    pub fn hasFlexProps(self: *const ParsedStyle) bool {
        return self.display == .flex or self.direction != null or self.wrap != null or
            self.justify != null or self.align_items != null or self.gap != null;
    }

    pub fn hasAnyBase(self: *const ParsedStyle) bool {
        const has_emitted_outline = self.outline_color != null or (self.outline_width != null and self.outline_width.? > 0);
        const has_emitted_border = self.border_color != null or
            (self.border_width != null and self.border_width.? > 0) or
            (self.border_left_width != null and self.border_left_width.? > 0);
        return self.display != null or self.direction != null or self.wrap != null or
            self.justify != null or self.align_items != null or self.align_self != null or
            self.flex_grow != null or self.flex_shrink != null or self.flex_basis != null or
            self.width != null or self.height != null or
            self.min_width != null or self.min_height != null or
            self.max_width != null or self.max_height != null or
            self.aspect_ratio != null or
            self.has_padding or self.has_margin or
            self.gap != null or self.position != null or self.top != null or self.right != null or
            self.bottom != null or self.left != null or self.has_z or self.bg != null or
            self.color != null or self.placeholder_color != null or self.scrollbar_color != null or
            self.font_size != null or self.line_height != null or self.scale != null or
            self.shadow_2xl or
            self.has_radius or has_emitted_border or has_emitted_outline or
            self.cursor != null or self.hover.items.len > 0 or self.focus.items.len > 0 or
            self.focus_within.items.len > 0 or self.active.items.len > 0;
    }
};

const StateAccum = struct {
    border_w: ?f32 = null,
    border_c: ?ColorVal = null,
    outline_w: ?f32 = null,
    outline_c: ?ColorVal = null,

    fn flush(self: StateAccum, a: std.mem.Allocator, dst: *std.ArrayListUnmanaged(StateStyle), ps: *const ParsedStyle) !void {
        if (self.border_w != null or self.border_c != null) {
            try dst.append(a, .{ .border = .{
                .width = self.border_w orelse ps.border_width orelse 1,
                .color = self.border_c orelse ps.border_color orelse ColorVal.fromHex24(0xE5E7EB),
            } });
        }
        if (self.outline_w != null or self.outline_c != null) {
            try dst.append(a, .{ .outline = .{
                .width = self.outline_w orelse ps.outline_width orelse 1,
                .color = self.outline_c orelse ps.outline_color orelse ColorVal.fromHex24(0xE5E7EB),
            } });
        }
    }
};

pub fn parseClasses(a: std.mem.Allocator, class_attr: []const u8) !ParsedStyle {
    var ps = ParsedStyle.init(a);
    errdefer ps.deinit();

    var hover_acc = StateAccum{};
    var focus_acc = StateAccum{};
    var fw_acc = StateAccum{};
    var active_acc = StateAccum{};

    var it = std.mem.tokenizeAny(u8, class_attr, " \t\r\n");
    while (it.next()) |raw_tok| {
        if (std.mem.startsWith(u8, raw_tok, "hover:")) {
            const tok = raw_tok["hover:".len..];
            if (!try parseStateToken(a, tok, &ps.hover, &hover_acc)) {
                try ps.ignored.append(a, raw_tok);
            }
            continue;
        }
        if (std.mem.startsWith(u8, raw_tok, "focus-within:")) {
            const tok = raw_tok["focus-within:".len..];
            if (!try parseStateToken(a, tok, &ps.focus_within, &fw_acc)) {
                try ps.ignored.append(a, raw_tok);
            }
            continue;
        }
        if (std.mem.startsWith(u8, raw_tok, "focus:")) {
            const tok = raw_tok["focus:".len..];
            if (!try parseStateToken(a, tok, &ps.focus, &focus_acc)) {
                try ps.ignored.append(a, raw_tok);
            }
            continue;
        }
        if (std.mem.startsWith(u8, raw_tok, "active:")) {
            const tok = raw_tok["active:".len..];
            if (!try parseStateToken(a, tok, &ps.active, &active_acc)) {
                try ps.ignored.append(a, raw_tok);
            }
            continue;
        }
        if (std.mem.startsWith(u8, raw_tok, "placeholder:")) {
            const tok = raw_tok["placeholder:".len..];
            if (std.mem.startsWith(u8, tok, "text-")) {
                if (parseColor(tok[5..])) |c| {
                    ps.placeholder_color = c;
                    continue;
                }
            }
            try ps.ignored.append(a, raw_tok);
            continue;
        }
        if (!applyBaseToken(&ps, raw_tok)) {
            try ps.ignored.append(a, raw_tok);
        }
    }

    try hover_acc.flush(a, &ps.hover, &ps);
    try focus_acc.flush(a, &ps.focus, &ps);
    try fw_acc.flush(a, &ps.focus_within, &ps);
    try active_acc.flush(a, &ps.active, &ps);

    return ps;
}

fn parseStateToken(
    a: std.mem.Allocator,
    tok: []const u8,
    dst: *std.ArrayListUnmanaged(StateStyle),
    acc: *StateAccum,
) !bool {
    if (std.mem.startsWith(u8, tok, "bg-")) {
        if (parseColor(tok[3..])) |c| {
            try dst.append(a, .{ .bg = c });
            return true;
        }
        return false;
    }
    if (std.mem.startsWith(u8, tok, "text-")) {
        const rest = tok[5..];
        if (parseFontSizeInfo(rest)) |fs| {
            try dst.append(a, .{ .font_size = fs.px });
            return true;
        }
        if (parseColor(rest)) |c| {
            try dst.append(a, .{ .color = c });
            return true;
        }
        return false;
    }
    if (std.mem.startsWith(u8, tok, "scale-")) {
        if (parseScale(tok[6..])) |sc| {
            try dst.append(a, .{ .scale = sc });
            return true;
        }
        return false;
    }
    if (std.mem.startsWith(u8, tok, "rounded")) {
        var r = RadiiVal{};
        if (applyRadius(&r, tok)) {
            try dst.append(a, .{ .radius = r });
            return true;
        }
        return false;
    }
    if (parseBorderToken(tok, &acc.border_w, &acc.border_c)) return true;
    if (parseOutlineToken(tok, &acc.outline_w, &acc.outline_c)) return true;
    if (std.mem.startsWith(u8, tok, "w-")) {
        if (parseDim(tok[2..], false)) |d| {
            try dst.append(a, .{ .width = d });
            return true;
        }
        return false;
    }
    if (std.mem.startsWith(u8, tok, "h-")) {
        if (parseDim(tok[2..], true)) |d| {
            try dst.append(a, .{ .height = d });
            return true;
        }
        return false;
    }
    if (std.mem.startsWith(u8, tok, "gap-")) {
        if (parseSpacing(tok[4..])) |g| {
            try dst.append(a, .{ .gap = g });
            return true;
        }
        return false;
    }
    if (parseZToken(tok)) |zv| {
        try dst.append(a, .{ .z = zv });
        return true;
    }
    if (parseCursor(tok)) |cur| {
        try dst.append(a, .{ .cursor = cur });
        return true;
    }
    if (std.mem.eql(u8, tok, "hidden")) {
        try dst.append(a, .{ .display = .none });
        return true;
    }
    if (std.mem.eql(u8, tok, "block")) {
        try dst.append(a, .{ .display = .block });
        return true;
    }
    if (std.mem.eql(u8, tok, "flex")) {
        try dst.append(a, .{ .display = .flex });
        return true;
    }
    return false;
}

const applyBaseToken = base_token.applyBaseToken;
const parseCursor = base_token.parseCursor;

const parseZToken = box.parseZToken;
const parseScale = box.parseScale;
const applyRadius = box.applyRadius;
const parseBorderToken = box.parseBorderToken;
const parseOutlineToken = box.parseOutlineToken;

const parseFontSizeInfo = values.parseFontSizeInfo;
const parseSpacing = values.parseSpacing;
const parseDim = values.parseDim;

const parseColor = color_impl.parseColor;
