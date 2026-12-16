//! Public root module for the native Zig UI and rendering engine (`@import("motor")`).
pub const ui = @import("ui/ui.zig");
pub const win32 = @import("win32.zig");
pub const window = @import("window.zig");
pub const layout = @import("layout.zig");
pub const font = @import("font.zig");
pub const renderer = @import("renderer.zig");
pub const raster = @import("raster.zig");
pub const cpubackend = @import("cpubackend.zig");
pub const d3d11 = @import("d3d11_backend.zig");
pub const svg = @import("svg.zig");
pub const media = @import("media.zig");
pub const model3d = @import("model3d.zig");
pub const shark_outline = @import("shark_outline.zig");
pub const packed_asset = @import("packed_asset.zig");
pub const devtrace = @import("devtrace.zig");

pub const translator = struct {
    pub const parser = @import("translator/parser.zig");
    pub const tailwind = @import("translator/tailwind.zig");
    pub const codegen = @import("translator/codegen.zig");
};
