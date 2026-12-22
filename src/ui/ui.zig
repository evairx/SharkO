const std = @import("std");
const layout = @import("../layout.zig");
const color = @import("color.zig");
const style = @import("style.zig");
const element = @import("element.zig");
const primitives = @import("primitives.zig");
const run_mod = @import("run.zig");
const text = @import("text.zig");
const media_elem = @import("media_elem.zig");
pub const hud = @import("hud.zig");

pub const Element = element.Element;
pub const NativeGlow = element.NativeGlow;
pub const Motion = element.Motion;
pub const Rgba = color.Rgba;
pub const Dim = style.Dim;
pub const Pos = style.Pos;
pub const Border = style.Border;
pub const Outline = style.Outline;
pub const Shadow = style.Shadow;
pub const Glass = style.Glass;
pub const Position = layout.Position;
pub const Display = layout.Display;
pub const Edges = layout.Edges;
pub const Style = style.Style;
pub const DragOptions = element.DragOptions;
pub const DragBounds = element.DragBounds;
pub const DragAxis = element.DragAxis;
pub const App = run_mod.App;
pub const Store = primitives.Store;

pub fn pos(x: f32, y: f32) Pos {
    return .{ .x = x, .y = y };
}

pub fn border(width: f32, hex: u32) Border {
    return .{ .width = width, .color = element.hexColor(hex) };
}

pub fn outline(width: f32, hex: u32) Outline {
    return .{ .width = width, .color = element.hexColor(hex) };
}

pub fn px(v: f32) Dim {
    return primitives.px(v);
}
pub fn pct(v: f32) Dim {
    return .{ .unit = .pct, .v = v };
}
pub fn rem(v: f32) Dim {
    return .{ .unit = .px, .v = v * style.root_font_size };
}
pub fn vh(v: f32) Dim {
    return .{ .unit = .vh, .v = v };
}
pub fn vw(v: f32) Dim {
    return .{ .unit = .vw, .v = v };
}

pub fn rgb(hex: u32) Rgba {
    return primitives.rgb(hex);
}

pub fn rgba(hex: u32) Rgba {
    return element.hexColor(hex);
}

pub const stores = primitives.stores;

pub const div = primitives.div;

pub const textNode = primitives.textNode;

pub const textStore = primitives.textStore;

pub const displayStore = primitives.displayStore;
pub const nativeGlowStore = primitives.nativeGlowStore;
pub const menuProgressStore = primitives.menuProgressStore;
pub const scaleStore = primitives.scaleStore;
pub const motionStore = primitives.motionStore;
pub const positionStore = primitives.positionStore;
pub const heightStore = primitives.heightStore;
pub const widthStore = primitives.widthStore;
pub const inputValueStore = primitives.inputValueStore;

pub const button = primitives.button;

pub fn svg(a: std.mem.Allocator, source: []const u8) !*Element {
    const e = try Element.create(a, .svg);
    errdefer {
        e.deinit();
        a.destroy(e);
    }
    e.has_image_subtree = true;
    e.media_state = try media_elem.MediaState.create(a, e, source, true);
    return e;
}

pub fn image(a: std.mem.Allocator, source: []const u8) !*Element {
    const e = try Element.create(a, .image);
    errdefer {
        e.deinit();
        a.destroy(e);
    }
    e.has_image_subtree = true;
    e.media_state = try media_elem.MediaState.create(a, e, source, false);
    return e;
}

pub const PreparedImage = media_elem.Prepared;
pub const newImageId = media_elem.allocImageId;
pub const Typesetter = text.Typesetter;
pub const TextSpan = text.Span;
pub const TextWord = Element.Word;
pub const TextSink = element.TextSink;
pub const TextPointerKind = element.TextPointerKind;
pub const requestFocus = @import("focus_request.zig").request;
pub const InputAtoms = @import("text_input.zig").Atoms;
pub const inputAtomIndex = @import("text_input.zig").atomIndex;
pub const input_atom_first = @import("text_input.zig").atom_first;

pub fn prepareImageThumbnail(a: std.mem.Allocator, source: []const u8, side: u32) !PreparedImage {
    return media_elem.Prepared.load(a, source, false, @max(side, 1), .square);
}

pub fn prepareImageFit(a: std.mem.Allocator, source: []const u8, max_side: u32) !PreparedImage {
    return media_elem.Prepared.load(a, source, false, @max(max_side, 1), .whole);
}

pub const inputText = primitives.inputText;

pub const canvas = primitives.canvas;

pub const CanvasPaint = element.CanvasPaint;

pub const Window = struct {
    title: []const u8,
    width: i32,
    height: i32,
    font_bytes: ?[]const u8 = null,
    bold_font_bytes: ?[]const u8 = null,
    black_font_bytes: ?[]const u8 = null,
    maximized: bool = false,

    pub fn size(self: *Window, width: i32, height: i32) *Window {
        self.width = width;
        self.height = height;
        return self;
    }

    pub fn maximize(self: *Window) *Window {
        self.maximized = true;
        return self;
    }

    pub fn fontBytes(self: *Window, bytes: []const u8) *Window {
        self.font_bytes = bytes;
        return self;
    }

    pub fn fontWeightBytes(self: *Window, bold: ?[]const u8, black: ?[]const u8) *Window {
        self.bold_font_bytes = bold;
        self.black_font_bytes = black;
        return self;
    }

    pub fn run(self: *Window, a: std.mem.Allocator, root: *Element) !void {
        var app = try run_mod.App.initWithFont(a, root, self.title, self.width, self.height, self.font_bytes);
        defer app.deinit();
        app.ends_process = true;
        app.maximized = self.maximized;
        if (self.bold_font_bytes) |b| app.addFace(.bold, b);
        if (self.black_font_bytes) |b| app.addFace(.black, b);
        try app.run();
    }
};

pub fn window(title: []const u8) Window {
    return .{ .title = title, .width = 800, .height = 600 };
}
