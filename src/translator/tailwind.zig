//! Tailwind CSS utility class translator for golayout's `ui` API.
//!
//! Resolves class strings left-to-right into structured base, hover, and active
//! styles that map directly to `ui.Element` chained methods and `ui.Style`.
const std = @import("std");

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

fn applyBaseToken(ps: *ParsedStyle, tok: []const u8) bool {
    if (parseAspectRatio(tok)) |ratio| {
        ps.aspect_ratio = ratio;
        return true;
    }
    if (std.mem.eql(u8, tok, "shadow-2xl")) {
        ps.shadow_2xl = true;
        return true;
    }

    // Display & flex.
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

    // Flex item sizing (`flex-1`, `flex-auto`, `flex-initial`, `flex-none`, `grow`, `shrink`, `basis-*`).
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

    // Native behavior no-ops (`resize-none`, `box-border`, `[scrollbar-width:*]`).
    if (std.mem.eql(u8, tok, "resize-none") or
        std.mem.eql(u8, tok, "box-border") or
        std.mem.startsWith(u8, tok, "[scrollbar-width:"))
    {
        return true;
    }

    // Arbitrary CSS scrollbar color (`[scrollbar-color:#3a3a3a_transparent]`).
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

    // Line height (`leading-relaxed`, `leading-normal`, `leading-6`, `leading-[1.5]`, `leading-[24px]`).
    if (std.mem.startsWith(u8, tok, "leading-")) {
        if (parseLineHeight(tok["leading-".len..])) |lh| {
            ps.line_height = lh;
            return true;
        }
        return false;
    }

    // Alignment.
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

    // Position.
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

    // Cursor.
    if (parseCursor(tok)) |cur| {
        ps.cursor = cur;
        return true;
    }

    // Width / height / size.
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

    // Padding.
    if (applyEdges(tok, 'p', &ps.padding, &ps.has_padding)) return true;

    // Margin (including negative `-m*`).
    if (applyEdges(tok, 'm', &ps.margin, &ps.has_margin)) return true;

    // Gap.
    if (std.mem.startsWith(u8, tok, "gap-")) {
        if (parseSpacing(tok[4..])) |g| {
            ps.gap = g;
            return true;
        }
        return false;
    }

    // Insets (including negative `-top-*`, `-left-*`, etc.).
    if (applyInset(ps, tok)) return true;

    // Z-index.
    if (parseZToken(tok)) |zv| {
        ps.has_z = true;
        ps.z = zv;
        return true;
    }

    // Background color.
    if (std.mem.startsWith(u8, tok, "bg-")) {
        if (parseColor(tok[3..])) |c| {
            ps.bg = c;
            return true;
        }
        return false;
    }

    // Text size or color.
    // In Tailwind CSS stylesheets, arbitrary font sizes (`text-[...]`) appear
    // after static font sizes (`text-sm`), so arbitrary utilities win the cascade
    // regardless of class-list order.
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

    // Scale.
    if (std.mem.startsWith(u8, tok, "scale-")) {
        if (parseScale(tok[6..])) |sc| {
            ps.scale = sc;
            return true;
        }
        return false;
    }

    // Border radius.
    if (std.mem.startsWith(u8, tok, "rounded")) {
        if (applyRadius(&ps.radius, tok)) {
            ps.has_radius = true;
            return true;
        }
        return false;
    }

    // CSS border (inside border-box) vs CSS outline / ring (outside border-box).
    if (parseBorderLeftToken(tok, &ps.border_left_width)) return true;
    if (parseBorderToken(tok, &ps.border_width, &ps.border_color)) return true;
    if (parseOutlineToken(tok, &ps.outline_width, &ps.outline_color)) return true;

    return false;
}

fn parseCursor(tok: []const u8) ?CursorKind {
    if (std.mem.eql(u8, tok, "cursor-pointer")) return .pointer;
    if (std.mem.eql(u8, tok, "cursor-grab")) return .grab;
    if (std.mem.eql(u8, tok, "cursor-grabbing")) return .grabbing;
    if (std.mem.eql(u8, tok, "cursor-default")) return .default;
    return null;
}

fn applyEdges(tok_in: []const u8, prefix: u8, edges: *EdgesVal, has: *bool) bool {
    var neg = false;
    var tok = tok_in;
    if (prefix == 'm' and tok.len > 1 and tok[0] == '-') {
        neg = true;
        tok = tok[1..];
    }
    if (tok.len < 3 or tok[0] != prefix) return false;

    const sign: f32 = if (neg) -1 else 1;
    if (tok[1] == '-') {
        const v = (parseSpacing(tok[2..]) orelse return false) * sign;
        edges.* = .{ .top = v, .right = v, .bottom = v, .left = v };
        has.* = true;
        return true;
    }
    if (tok.len >= 4 and tok[2] == '-') {
        const v = (parseSpacing(tok[3..]) orelse return false) * sign;
        switch (tok[1]) {
            'x' => {
                edges.left = v;
                edges.right = v;
            },
            'y' => {
                edges.top = v;
                edges.bottom = v;
            },
            't' => edges.top = v,
            'r' => edges.right = v,
            'b' => edges.bottom = v,
            'l' => edges.left = v,
            else => return false,
        }
        has.* = true;
        return true;
    }
    return false;
}

fn applyInset(ps: *ParsedStyle, tok_in: []const u8) bool {
    var neg = false;
    var tok = tok_in;
    if (tok.len > 1 and tok[0] == '-') {
        neg = true;
        tok = tok[1..];
    }
    const sign: f32 = if (neg) -1 else 1;

    if (std.mem.startsWith(u8, tok, "inset-x-")) {
        const v = (parseSpacing(tok[8..]) orelse return false) * sign;
        ps.left = v;
        ps.right = v;
        return true;
    }
    if (std.mem.startsWith(u8, tok, "inset-y-")) {
        const v = (parseSpacing(tok[8..]) orelse return false) * sign;
        ps.top = v;
        ps.bottom = v;
        return true;
    }
    if (std.mem.startsWith(u8, tok, "inset-")) {
        const v = (parseSpacing(tok[6..]) orelse return false) * sign;
        ps.top = v;
        ps.right = v;
        ps.bottom = v;
        ps.left = v;
        return true;
    }
    if (std.mem.startsWith(u8, tok, "top-")) {
        ps.top = (parseSpacing(tok[4..]) orelse return false) * sign;
        return true;
    }
    if (std.mem.startsWith(u8, tok, "right-")) {
        ps.right = (parseSpacing(tok[6..]) orelse return false) * sign;
        return true;
    }
    if (std.mem.startsWith(u8, tok, "bottom-")) {
        ps.bottom = (parseSpacing(tok[7..]) orelse return false) * sign;
        return true;
    }
    if (std.mem.startsWith(u8, tok, "left-")) {
        ps.left = (parseSpacing(tok[5..]) orelse return false) * sign;
        return true;
    }
    return false;
}

fn parseZToken(tok_in: []const u8) ??i32 {
    if (std.mem.eql(u8, tok_in, "z-auto")) return @as(?i32, null);
    var neg = false;
    var tok = tok_in;
    if (std.mem.startsWith(u8, tok, "-z-")) {
        neg = true;
        tok = tok[1..];
    }
    if (!std.mem.startsWith(u8, tok, "z-")) return null;
    const rest = tok[2..];
    if (rest.len >= 3 and rest[0] == '[' and rest[rest.len - 1] == ']') {
        const v = std.fmt.parseInt(i32, rest[1 .. rest.len - 1], 10) catch return null;
        return @as(?i32, if (neg) -v else v);
    }
    const v = std.fmt.parseInt(i32, rest, 10) catch return null;
    return @as(?i32, if (neg) -v else v);
}

fn parseScale(rest: []const u8) ?f32 {
    if (rest.len >= 3 and rest[0] == '[' and rest[rest.len - 1] == ']') {
        const inner = rest[1 .. rest.len - 1];
        if (std.mem.endsWith(u8, inner, "%")) {
            const p = std.fmt.parseFloat(f32, inner[0 .. inner.len - 1]) catch return null;
            return p / 100.0;
        }
        return std.fmt.parseFloat(f32, inner) catch null;
    }
    const pct = std.fmt.parseFloat(f32, rest) catch return null;
    return pct / 100.0;
}

fn applyRadius(r: *RadiiVal, tok: []const u8) bool {
    if (std.mem.eql(u8, tok, "rounded")) {
        r.* = .{ .tl = 4, .tr = 4, .br = 4, .bl = 4 };
        return true;
    }
    if (!std.mem.startsWith(u8, tok, "rounded-")) return false;
    const rest = tok["rounded-".len..];

    const corners = [_]struct { prefix: []const u8, tl: bool, tr: bool, br: bool, bl: bool }{
        .{ .prefix = "tl", .tl = true, .tr = false, .br = false, .bl = false },
        .{ .prefix = "tr", .tl = false, .tr = true, .br = false, .bl = false },
        .{ .prefix = "br", .tl = false, .tr = false, .br = true, .bl = false },
        .{ .prefix = "bl", .tl = false, .tr = false, .br = false, .bl = true },
        .{ .prefix = "t", .tl = true, .tr = true, .br = false, .bl = false },
        .{ .prefix = "r", .tl = false, .tr = true, .br = true, .bl = false },
        .{ .prefix = "b", .tl = false, .tr = false, .br = true, .bl = true },
        .{ .prefix = "l", .tl = true, .tr = false, .br = false, .bl = true },
    };

    for (corners) |c| {
        if (std.mem.eql(u8, rest, c.prefix)) {
            setRadiiMask(r, c.tl, c.tr, c.br, c.bl, 4);
            return true;
        }
        if (rest.len > c.prefix.len + 1 and std.mem.startsWith(u8, rest, c.prefix) and rest[c.prefix.len] == '-') {
            const val = parseRadiusValue(rest[c.prefix.len + 1 ..]) orelse return false;
            setRadiiMask(r, c.tl, c.tr, c.br, c.bl, val);
            return true;
        }
    }

    const val = parseRadiusValue(rest) orelse return false;
    r.* = .{ .tl = val, .tr = val, .br = val, .bl = val };
    return true;
}

fn setRadiiMask(r: *RadiiVal, tl: bool, tr: bool, br: bool, bl: bool, v: f32) void {
    if (tl) r.tl = v;
    if (tr) r.tr = v;
    if (br) r.br = v;
    if (bl) r.bl = v;
}

fn parseRadiusValue(s: []const u8) ?f32 {
    if (std.mem.eql(u8, s, "none")) return 0;
    if (std.mem.eql(u8, s, "xs") or std.mem.eql(u8, s, "sm")) return 2;
    if (std.mem.eql(u8, s, "md")) return 6;
    if (std.mem.eql(u8, s, "lg")) return 8;
    if (std.mem.eql(u8, s, "xl")) return 12;
    if (std.mem.eql(u8, s, "2xl")) return 16;
    if (std.mem.eql(u8, s, "3xl")) return 24;
    if (std.mem.eql(u8, s, "full")) return 9999;
    return parseBracketPx(s);
}

fn parseBorderToken(tok: []const u8, width_out: *?f32, color_out: *?ColorVal) bool {
    if (std.mem.eql(u8, tok, "border")) {
        width_out.* = 1;
        return true;
    }
    if (!std.mem.startsWith(u8, tok, "border-")) return false;
    const rest = tok["border-".len..];
    if (std.mem.eql(u8, rest, "none")) {
        width_out.* = 0;
        return true;
    }
    if (parseBracketPx(rest)) |w| {
        width_out.* = w;
        return true;
    }
    if (std.fmt.parseFloat(f32, rest)) |w| {
        width_out.* = w;
        return true;
    } else |_| {}
    if (parseColor(rest)) |c| {
        color_out.* = c;
        return true;
    }
    return false;
}

fn parseBorderLeftToken(tok: []const u8, width_out: *?f32) bool {
    if (std.mem.eql(u8, tok, "border-l")) {
        width_out.* = 1;
        return true;
    }
    if (!std.mem.startsWith(u8, tok, "border-l-")) return false;
    const rest = tok["border-l-".len..];
    if (std.mem.eql(u8, rest, "none")) {
        width_out.* = 0;
        return true;
    }
    if (parseBracketPx(rest)) |w| {
        width_out.* = w;
        return true;
    }
    if (std.fmt.parseFloat(f32, rest)) |w| {
        width_out.* = w;
        return true;
    } else |_| {}
    return false;
}

fn parseAspectRatio(tok: []const u8) ?f32 {
    if (std.mem.eql(u8, tok, "aspect-video")) return 16.0 / 9.0;
    if (std.mem.eql(u8, tok, "aspect-square")) return 1;
    if (!std.mem.startsWith(u8, tok, "aspect-[")) return null;
    if (tok.len < 10 or tok[tok.len - 1] != ']') return null;
    const inner = tok[8 .. tok.len - 1];
    const slash = std.mem.indexOfScalar(u8, inner, '/') orelse return null;
    const width = std.fmt.parseFloat(f32, inner[0..slash]) catch return null;
    const height = std.fmt.parseFloat(f32, inner[slash + 1 ..]) catch return null;
    if (!(width > 0 and height > 0)) return null;
    return width / height;
}

fn parseOutlineToken(tok: []const u8, width_out: *?f32, color_out: *?ColorVal) bool {
    if (std.mem.eql(u8, tok, "outline") or std.mem.eql(u8, tok, "ring")) {
        width_out.* = 1;
        return true;
    }
    const prefixes = [_][]const u8{ "outline-", "ring-" };
    for (prefixes) |pref| {
        if (std.mem.startsWith(u8, tok, pref)) {
            const rest = tok[pref.len..];
            if (std.mem.eql(u8, rest, "none")) {
                width_out.* = 0;
                return true;
            }
            if (parseBracketPx(rest)) |w| {
                width_out.* = w;
                return true;
            }
            if (std.fmt.parseFloat(f32, rest)) |w| {
                width_out.* = w;
                return true;
            } else |_| {}
            if (parseColor(rest)) |c| {
                color_out.* = c;
                return true;
            }
            return false;
        }
    }
    return false;
}

const FontSizeInfo = struct { px: f32, arbitrary: bool };

fn parseFontSizeInfo(rest_in: []const u8) ?FontSizeInfo {
    // Strip optional Tailwind line-height modifier (e.g. `text-sm/6`).
    const rest = if (std.mem.indexOfScalar(u8, rest_in, '/')) |slash|
        rest_in[0..slash]
    else
        rest_in;

    const sizes = [_]struct { name: []const u8, px: f32 }{
        .{ .name = "xs", .px = 12 },
        .{ .name = "sm", .px = 14 },
        .{ .name = "base", .px = 16 },
        .{ .name = "lg", .px = 18 },
        .{ .name = "xl", .px = 20 },
        .{ .name = "2xl", .px = 24 },
        .{ .name = "3xl", .px = 30 },
        .{ .name = "4xl", .px = 36 },
        .{ .name = "5xl", .px = 48 },
        .{ .name = "6xl", .px = 60 },
        .{ .name = "7xl", .px = 72 },
        .{ .name = "8xl", .px = 96 },
        .{ .name = "9xl", .px = 128 },
    };
    for (sizes) |s| {
        if (std.mem.eql(u8, rest, s.name)) return .{ .px = s.px, .arbitrary = false };
    }
    // Arbitrary font size like `text-[13px]` or `text-[1.25rem]` (not `text-[#fff]`).
    if (rest.len >= 4 and rest[0] == '[' and rest[1] != '#') {
        const px = parseBracketPx(rest) orelse return null;
        return .{ .px = px, .arbitrary = true };
    }
    return null;
}

fn parseLineHeight(rest: []const u8) ?LineHeightVal {
    const named = [_]struct { name: []const u8, mul: f32 }{
        .{ .name = "none", .mul = 1.0 },
        .{ .name = "tight", .mul = 1.25 },
        .{ .name = "snug", .mul = 1.375 },
        .{ .name = "normal", .mul = 1.5 },
        .{ .name = "relaxed", .mul = 1.625 },
        .{ .name = "loose", .mul = 2.0 },
    };
    for (named) |n| {
        if (std.mem.eql(u8, rest, n.name)) return .{ .mult = n.mul };
    }
    if (rest.len >= 3 and rest[0] == '[' and rest[rest.len - 1] == ']') {
        if (parseBracketPx(rest)) |px| return .{ .px = px };
        const inner = rest[1 .. rest.len - 1];
        if (std.fmt.parseFloat(f32, inner)) |m| {
            if (m > 0) return .{ .mult = m };
        } else |_| {}
        return null;
    }
    if (parseSpacing(rest)) |px| return .{ .px = px };
    return null;
}

fn parseSpacing(s: []const u8) ?f32 {
    if (std.mem.eql(u8, s, "px")) return 1;
    if (parseBracketPx(s)) |v| return v;
    const n = std.fmt.parseFloat(f32, s) catch return null;
    if (n < 0) return null;
    return n * 4.0;
}

fn parseBracketPx(s: []const u8) ?f32 {
    if (s.len < 3 or s[0] != '[' or s[s.len - 1] != ']') return null;
    const inner = s[1 .. s.len - 1];
    if (std.mem.endsWith(u8, inner, "px")) {
        return std.fmt.parseFloat(f32, inner[0 .. inner.len - 2]) catch null;
    }
    if (std.mem.endsWith(u8, inner, "rem")) {
        const v = std.fmt.parseFloat(f32, inner[0 .. inner.len - 3]) catch return null;
        return v * 16.0;
    }
    return null;
}

fn parseDim(s: []const u8, is_height: bool) ?DimVal {
    if (std.mem.eql(u8, s, "auto")) return .auto;
    if (std.mem.eql(u8, s, "full")) return .{ .pct = 100 };
    if (std.mem.eql(u8, s, "px")) return .{ .px = 1 };

    if (is_height) {
        if (std.mem.eql(u8, s, "screen") or std.mem.eql(u8, s, "dvh") or std.mem.eql(u8, s, "svh") or std.mem.eql(u8, s, "lvh")) {
            return .{ .vh = 100 };
        }
    } else {
        if (std.mem.eql(u8, s, "screen") or std.mem.eql(u8, s, "dvw") or std.mem.eql(u8, s, "svw") or std.mem.eql(u8, s, "lvw")) {
            return .{ .vw = 100 };
        }
        const named_w = [_]struct { name: []const u8, px: f32 }{
            .{ .name = "3xs", .px = 256 },
            .{ .name = "2xs", .px = 288 },
            .{ .name = "xs", .px = 320 },
            .{ .name = "sm", .px = 384 },
            .{ .name = "md", .px = 448 },
            .{ .name = "lg", .px = 512 },
            .{ .name = "xl", .px = 576 },
            .{ .name = "2xl", .px = 672 },
            .{ .name = "3xl", .px = 768 },
            .{ .name = "4xl", .px = 896 },
            .{ .name = "5xl", .px = 1024 },
            .{ .name = "6xl", .px = 1152 },
            .{ .name = "7xl", .px = 1280 },
        };
        for (named_w) |nw| {
            if (std.mem.eql(u8, s, nw.name)) return .{ .px = nw.px };
        }
    }

    // Arbitrary `[value]`.
    if (s.len >= 3 and s[0] == '[' and s[s.len - 1] == ']') {
        const inner = s[1 .. s.len - 1];
        if (parseViewportCalc(inner)) |d| return d;
        if (std.mem.endsWith(u8, inner, "px")) {
            const v = std.fmt.parseFloat(f32, inner[0 .. inner.len - 2]) catch return null;
            return .{ .px = v };
        }
        if (std.mem.endsWith(u8, inner, "rem")) {
            const v = std.fmt.parseFloat(f32, inner[0 .. inner.len - 3]) catch return null;
            return .{ .rem = v };
        }
        if (std.mem.endsWith(u8, inner, "%")) {
            const v = std.fmt.parseFloat(f32, inner[0 .. inner.len - 1]) catch return null;
            return .{ .pct = v };
        }
        const vh_suffixes = [_][]const u8{ "dvh", "svh", "lvh", "vh" };
        for (vh_suffixes) |suf| {
            if (std.mem.endsWith(u8, inner, suf)) {
                const v = std.fmt.parseFloat(f32, inner[0 .. inner.len - suf.len]) catch return null;
                return .{ .vh = v };
            }
        }
        const vw_suffixes = [_][]const u8{ "dvw", "svw", "lvw", "vw" };
        for (vw_suffixes) |suf| {
            if (std.mem.endsWith(u8, inner, suf)) {
                const v = std.fmt.parseFloat(f32, inner[0 .. inner.len - suf.len]) catch return null;
                return .{ .vw = v };
            }
        }
        return null;
    }

    // Fractions like `1/2`, `2/3`, `5/12`.
    if (std.mem.indexOfScalar(u8, s, '/')) |slash| {
        const num = std.fmt.parseFloat(f32, s[0..slash]) catch return null;
        const den = std.fmt.parseFloat(f32, s[slash + 1 ..]) catch return null;
        if (den <= 0 or num < 0) return null;
        return .{ .pct = (num * 100.0) / den };
    }

    // Numeric spacing scale (`w-64` -> 256px).
    const n = std.fmt.parseFloat(f32, s) catch return null;
    if (n < 0) return null;
    return .{ .px = n * 4.0 };
}

fn parseViewportCalc(inner: []const u8) ?DimVal {
    if (!std.mem.startsWith(u8, inner, "calc(") or inner.len < 7 or inner[inner.len - 1] != ')') return null;
    const expr = inner[5 .. inner.len - 1];
    const op_rel = std.mem.indexOfAny(u8, expr[1..], "+-") orelse return null;
    const split = op_rel + 1;
    const op = expr[split];
    const viewport = expr[0..split];
    const offset = expr[split + 1 ..];

    const viewport_suffixes = [_][]const u8{ "dvh", "svh", "lvh", "vh" };
    var percent: ?f32 = null;
    for (viewport_suffixes) |suffix| {
        if (std.mem.endsWith(u8, viewport, suffix)) {
            percent = std.fmt.parseFloat(f32, viewport[0 .. viewport.len - suffix.len]) catch return null;
            break;
        }
    }
    const p = percent orelse return null;
    var px: f32 = undefined;
    if (std.mem.endsWith(u8, offset, "rem")) {
        const rem = std.fmt.parseFloat(f32, offset[0 .. offset.len - 3]) catch return null;
        px = rem * 16;
    } else if (std.mem.endsWith(u8, offset, "px")) {
        px = std.fmt.parseFloat(f32, offset[0 .. offset.len - 2]) catch return null;
    } else {
        return null;
    }
    if (op == '-') px = -px;
    return .{ .vh_offset = .{ .percent = p, .px = px } };
}

fn parseColor(raw: []const u8) ?ColorVal {
    var base_part = raw;
    var alpha_opt: ?u8 = null;

    if (std.mem.indexOfScalar(u8, raw, '/')) |slash| {
        base_part = raw[0..slash];
        const op_str = raw[slash + 1 ..];
        if (op_str.len >= 3 and op_str[0] == '[' and op_str[op_str.len - 1] == ']') {
            const f = std.fmt.parseFloat(f32, op_str[1 .. op_str.len - 1]) catch return null;
            const clamped = std.math.clamp(f, 0.0, 1.0);
            alpha_opt = @intFromFloat(@round(clamped * 255.0));
        } else {
            const pct = std.fmt.parseFloat(f32, op_str) catch return null;
            const clamped = std.math.clamp(pct, 0.0, 100.0);
            alpha_opt = @intFromFloat(@round(clamped * 2.55));
        }
    }

    var col: ColorVal = undefined;
    if (std.mem.eql(u8, base_part, "black")) {
        col = ColorVal.fromHex24(0x000000);
    } else if (std.mem.eql(u8, base_part, "white")) {
        col = ColorVal.fromHex24(0xFFFFFF);
    } else if (std.mem.eql(u8, base_part, "transparent")) {
        return .{ .r = 0, .g = 0, .b = 0, .a = 0 };
    } else if (base_part.len >= 5 and base_part[0] == '[' and base_part[1] == '#' and base_part[base_part.len - 1] == ']') {
        col = parseHexBytes(base_part[2 .. base_part.len - 1]) orelse return null;
    } else {
        const dash = std.mem.lastIndexOfScalar(u8, base_part, '-') orelse return null;
        const family = base_part[0..dash];
        const shade_str = base_part[dash + 1 ..];
        const shade_idx = shadeIndex(shade_str) orelse return null;
        const hex = lookupPalette(family, shade_idx) orelse return null;
        col = ColorVal.fromHex24(hex);
    }

    if (alpha_opt) |a| col.a = a;
    return col;
}

fn parseHexBytes(h: []const u8) ?ColorVal {
    if (h.len == 3) {
        const r = hexNibble(h[0]) orelse return null;
        const g = hexNibble(h[1]) orelse return null;
        const b = hexNibble(h[2]) orelse return null;
        return .{ .r = r * 17, .g = g * 17, .b = b * 17, .a = 255 };
    }
    if (h.len == 4) {
        const r = hexNibble(h[0]) orelse return null;
        const g = hexNibble(h[1]) orelse return null;
        const b = hexNibble(h[2]) orelse return null;
        const a = hexNibble(h[3]) orelse return null;
        return .{ .r = r * 17, .g = g * 17, .b = b * 17, .a = a * 17 };
    }
    if (h.len == 6) {
        return .{
            .r = hexByte(h[0], h[1]) orelse return null,
            .g = hexByte(h[2], h[3]) orelse return null,
            .b = hexByte(h[4], h[5]) orelse return null,
            .a = 255,
        };
    }
    if (h.len == 8) {
        return .{
            .r = hexByte(h[0], h[1]) orelse return null,
            .g = hexByte(h[2], h[3]) orelse return null,
            .b = hexByte(h[4], h[5]) orelse return null,
            .a = hexByte(h[6], h[7]) orelse return null,
        };
    }
    return null;
}

fn hexNibble(c: u8) ?u8 {
    if (c >= '0' and c <= '9') return c - '0';
    if (c >= 'a' and c <= 'f') return c - 'a' + 10;
    if (c >= 'A' and c <= 'F') return c - 'A' + 10;
    return null;
}

fn hexByte(hi: u8, lo: u8) ?u8 {
    return (hexNibble(hi) orelse return null) * 16 + (hexNibble(lo) orelse return null);
}

fn shadeIndex(s: []const u8) ?usize {
    const shades = [_][]const u8{ "50", "100", "200", "300", "400", "500", "600", "700", "800", "900", "950" };
    for (shades, 0..) |sh, idx| {
        if (std.mem.eql(u8, s, sh)) return idx;
    }
    return null;
}

const Family = struct {
    name: []const u8,
    shades: [11]u24,
};

// Standard Tailwind CSS color palette (50..950).
const palette = [_]Family{
    .{ .name = "slate", .shades = .{ 0xF8FAFC, 0xF1F5F9, 0xE2E8F0, 0xCBD5E1, 0x94A3B8, 0x64748B, 0x475569, 0x334155, 0x1E293B, 0x0F172A, 0x020617 } },
    .{ .name = "gray", .shades = .{ 0xF9FAFB, 0xF3F4F6, 0xE5E7EB, 0xD1D5DB, 0x9CA3AF, 0x6B7280, 0x4B5563, 0x374151, 0x1F2937, 0x111827, 0x030712 } },
    .{ .name = "zinc", .shades = .{ 0xFAFAFA, 0xF4F4F5, 0xE4E4E7, 0xD4D4D8, 0xA1A1AA, 0x71717A, 0x52525B, 0x3F3F46, 0x27272A, 0x18181B, 0x09090B } },
    .{ .name = "neutral", .shades = .{ 0xFAFAFA, 0xF5F5F5, 0xE5E5E5, 0xD4D4D4, 0xA3A3A3, 0x737373, 0x525252, 0x404040, 0x262626, 0x171717, 0x0A0A0A } },
    .{ .name = "stone", .shades = .{ 0xFAFAF9, 0xF5F5F4, 0xE7E5E4, 0xD6D3D1, 0xA8A29E, 0x78716C, 0x57534E, 0x44403C, 0x292524, 0x1C1917, 0x0C0A09 } },
    .{ .name = "red", .shades = .{ 0xFEF2F2, 0xFEE2E2, 0xFECACA, 0xFCA5A5, 0xF87171, 0xEF4444, 0xDC2626, 0xB91C1C, 0x991B1B, 0x7F1D1D, 0x450A0A } },
    .{ .name = "orange", .shades = .{ 0xFFF7ED, 0xFFEDD5, 0xFED7AA, 0xFDBA74, 0xFB923C, 0xF97316, 0xEA580C, 0xC2410C, 0x9A3412, 0x7C2D12, 0x431407 } },
    .{ .name = "amber", .shades = .{ 0xFFFBEB, 0xFEF3C7, 0xFDE68A, 0xFCD34D, 0xFBBF24, 0xF59E0B, 0xD97706, 0xB45309, 0x92400E, 0x78350F, 0x451A03 } },
    .{ .name = "yellow", .shades = .{ 0xFEFCE8, 0xFEF9C3, 0xFEF08A, 0xFDE047, 0xFACC15, 0xEAB308, 0xCA8A04, 0xA16207, 0x854D0E, 0x713F12, 0x422006 } },
    .{ .name = "lime", .shades = .{ 0xF7FEE7, 0xECFCCB, 0xD9F99D, 0xBEF264, 0xA3E635, 0x84CC16, 0x65A30D, 0x4D7C0F, 0x3F6212, 0x365314, 0x1A2E05 } },
    .{ .name = "green", .shades = .{ 0xF0FDF4, 0xDCFCE7, 0xBBF7D0, 0x86EFAC, 0x4ADE80, 0x22C55E, 0x16A34A, 0x15803D, 0x166534, 0x14532D, 0x052E16 } },
    .{ .name = "emerald", .shades = .{ 0xECFDF5, 0xD1FAE5, 0xA7F3D0, 0x6EE7B7, 0x34D399, 0x10B981, 0x059669, 0x047857, 0x065F46, 0x064E3B, 0x022C22 } },
    .{ .name = "teal", .shades = .{ 0xF0FDFA, 0xCCFBF1, 0x99F6E4, 0x5EEAD4, 0x2DD4BF, 0x14B8A6, 0x0D9488, 0x0F766E, 0x115E59, 0x134E4A, 0x042F2E } },
    .{ .name = "cyan", .shades = .{ 0xECFEFF, 0xCFFAFE, 0xA5F3FC, 0x67E8F9, 0x22D3EE, 0x06B6D4, 0x0891B2, 0x0E7490, 0x155E75, 0x164E63, 0x083344 } },
    .{ .name = "sky", .shades = .{ 0xF0F9FF, 0xE0F2FE, 0xBAE6FD, 0x7DD3FC, 0x38BDF8, 0x0EA5E9, 0x0284C7, 0x0369A1, 0x075985, 0x0C4A6E, 0x082F49 } },
    .{ .name = "blue", .shades = .{ 0xEFF6FF, 0xDBEAFE, 0xBFDBFE, 0x93C5FD, 0x60A5FA, 0x3B82F6, 0x2563EB, 0x1D4ED8, 0x1E40AF, 0x1E3A8A, 0x172554 } },
    .{ .name = "indigo", .shades = .{ 0xEEF2FF, 0xE0E7FF, 0xC7D2FE, 0xA5B4FC, 0x818CF8, 0x6366F1, 0x4F46E5, 0x4338CA, 0x3730A3, 0x312E81, 0x1E1B4B } },
    .{ .name = "violet", .shades = .{ 0xF5F3FF, 0xEDE9FE, 0xDDD6FE, 0xC4B5FD, 0xA78BFA, 0x8B5CF6, 0x7C3AED, 0x6D28D9, 0x5B21B6, 0x4C1D95, 0x2E1065 } },
    .{ .name = "purple", .shades = .{ 0xFAF5FF, 0xF3E8FF, 0xE9D5FF, 0xD8B4FE, 0xC084FC, 0xA855F7, 0x9333EA, 0x7E22CE, 0x6B21A8, 0x581C87, 0x3B0764 } },
    .{ .name = "fuchsia", .shades = .{ 0xFDF4FF, 0xFAE8FF, 0xF5D0FE, 0xF0ABFC, 0xE879F9, 0xD946EF, 0xC026D3, 0xA21CAF, 0x86198F, 0x701A75, 0x4A044E } },
    .{ .name = "pink", .shades = .{ 0xFDF2F8, 0xFCE7F3, 0xFBCFE8, 0xF9A8D4, 0xF472B6, 0xEC4899, 0xDB2777, 0xBE185D, 0x9D174D, 0x831843, 0x500724 } },
    .{ .name = "rose", .shades = .{ 0xFFF1F2, 0xFFE4E6, 0xFECDD3, 0xFDA4AF, 0xFB7185, 0xF43F5E, 0xE11D48, 0xBE123C, 0x9F1239, 0x881337, 0x4C0519 } },
};

fn lookupPalette(family: []const u8, shade_idx: usize) ?u24 {
    for (palette) |f| {
        if (std.mem.eql(u8, f.name, family)) return f.shades[shade_idx];
    }
    return null;
}
