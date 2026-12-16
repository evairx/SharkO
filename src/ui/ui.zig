//! Public API in the style of golayout's `ui` package, expressed with Zig
//! method chaining: `ui.div(a).flex().bg(0x191919).children(...)`.
const std = @import("std");
const layout = @import("../layout.zig");
const color = @import("color.zig");
const style = @import("style.zig");
const element = @import("element.zig");
const primitives = @import("primitives.zig");
const run_mod = @import("run.zig");
const text = @import("text.zig");
const media_elem = @import("media_elem.zig");

pub const Element = element.Element;
pub const NativeGlow = element.NativeGlow;
pub const Motion = element.Motion;
pub const Rgba = color.Rgba;
pub const Dim = style.Dim;
pub const Pos = style.Pos;
pub const Border = style.Border;
pub const Outline = style.Outline;
pub const Shadow = style.Shadow;
pub const Position = layout.Position;
pub const Display = layout.Display;
pub const Edges = layout.Edges;
pub const Style = style.Style;
pub const DragOptions = element.DragOptions;
pub const DragBounds = element.DragBounds;
pub const DragAxis = element.DragAxis;
pub const App = run_mod.App;
pub const Store = primitives.Store;

/// Position helper for `.pos(...)` and `.draggable(.{ .pos = ui.pos(x, y) })`.
pub fn pos(x: f32, y: f32) Pos {
    return .{ .x = x, .y = y };
}

/// Border helper for `.border(...)` and style slices (`ui.border(1, 0x1AFFFFFF)`).
pub fn border(width: f32, hex: u32) Border {
    return .{ .width = width, .color = element.hexColor(hex) };
}

/// Outline helper for `.outline(...)` and style slices (`ui.outline(2, 0x2C3E50)`).
pub fn outline(width: f32, hex: u32) Outline {
    return .{ .width = width, .color = element.hexColor(hex) };
}

/// Logical-pixel helpers.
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

/// A color from 0xRRGGBB (or 0xAARRGGBB).
pub fn rgb(hex: u32) Rgba {
    return primitives.rgb(hex);
}

pub fn rgba(hex: u32) Rgba {
    return element.hexColor(hex);
}

/// Creates a reactive Store(T) initialized with `initial`.
pub const stores = primitives.stores;

/// A box. Children are added with `.children(&.{...})`.
pub const div = primitives.div;

/// A run of text.
pub const textNode = primitives.textNode;

/// A reactive run of text bound to a Store(T).
pub const textStore = primitives.textStore;

/// Binds an element's display mode to a boolean Store.
pub const displayStore = primitives.displayStore;
pub const nativeGlowStore = primitives.nativeGlowStore;
pub const menuProgressStore = primitives.menuProgressStore;
pub const scaleStore = primitives.scaleStore;
pub const motionStore = primitives.motionStore;
pub const positionStore = primitives.positionStore;

/// A clickable button container (Flex, centered, hand cursor).
/// Pass an empty `label` when attaching custom children such as `ui.svg(...)`.
pub const button = primitives.button;

/// An SVG vector graphic from inline `<svg>...</svg>`, file path, base64/data URI, or HTTPS URL.
/// Inherits `currentColor` from ancestor text color (including hover/active styles).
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

/// A raster (PNG, JPEG, BMP, GIF, TIFF, ICO) or SVG image from file path, base64/data URI, or HTTPS URL.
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

/// Media read and decoded off the UI thread, waiting for `Element.setImagePrepared`.
pub const PreparedImage = media_elem.Prepared;

/// Reads and decodes a local `source` as `setImageThumbnail` shows it on a `ui.image`, without
/// touching any element, so a worker thread can do the slow part. `a` must be the allocator the
/// element was created with. Check `decoded()` to know whether it was a readable image.
pub fn prepareImageThumbnail(a: std.mem.Allocator, source: []const u8, side: u32) !PreparedImage {
    return media_elem.Prepared.load(a, source, false, @max(side, 1));
}

/// An editable UTF-8 text input / textarea styled with the same chained API.
pub const inputText = primitives.inputText;

/// A box painted each frame by a `.paintCanvas(...)` callback.
pub const canvas = primitives.canvas;

pub const CanvasPaint = element.CanvasPaint;

pub const Window = struct {
    title: []const u8,
    width: i32,
    height: i32,
    font_bytes: ?[]const u8 = null,
    bold_font_bytes: ?[]const u8 = null,
    black_font_bytes: ?[]const u8 = null,

    pub fn size(self: *Window, width: i32, height: i32) *Window {
        self.width = width;
        self.height = height;
        return self;
    }

    /// Preloads a TTF, WOFF, or WOFF2 font buffer before creating the window.
    pub fn fontBytes(self: *Window, bytes: []const u8) *Window {
        self.font_bytes = bytes;
        return self;
    }

    /// Preloads the bold (700) and black (900) faces of the same family as `fontBytes`, for
    /// text set with `fontWeight`.
    pub fn fontWeightBytes(self: *Window, bold: ?[]const u8, black: ?[]const u8) *Window {
        self.bold_font_bytes = bold;
        self.black_font_bytes = black;
        return self;
    }

    pub fn run(self: *Window, a: std.mem.Allocator, root: *Element) !void {
        var app = try run_mod.App.initWithFont(a, root, self.title, self.width, self.height, self.font_bytes);
        defer app.deinit();
        app.ends_process = true;
        if (self.bold_font_bytes) |b| app.addFace(.bold, b);
        if (self.black_font_bytes) |b| app.addFace(.black, b);
        try app.run();
    }
};

pub fn window(title: []const u8) Window {
    return .{ .title = title, .width = 800, .height = 600 };
}
