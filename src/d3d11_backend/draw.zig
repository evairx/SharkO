const std = @import("std");
const r = @import("../renderer.zig");
const d3d11_backend = @import("../d3d11_backend.zig");
const types = @import("types.zig");
const com = @import("com.zig");
const dxgi_format_b8g8r8a8_unorm = d3d11_backend.dxgi_format_b8g8r8a8_unorm;
const d3d11_bind_shader_resource = d3d11_backend.d3d11_bind_shader_resource;
const d3d11_usage_default = d3d11_backend.d3d11_usage_default;
const d3d11_misc_buffer_structured = d3d11_backend.d3d11_misc_buffer_structured;
const d3d11_primitive_topology_triangle_list = d3d11_backend.d3d11_primitive_topology_triangle_list;
const Texture2DDesc = types.Texture2DDesc;
const SubresourceData = types.SubresourceData;
const BufferDesc = types.BufferDesc;
const Viewport = types.Viewport;
const FrameConstants = types.FrameConstants;
const Box = types.Box;
const Backend = d3d11_backend.Backend;
const method = com.method;
const release = com.release;

pub fn updateQuadBuffer(self: *Backend, verts: []const f32) !void {
    const bytes_usize = std.math.mul(usize, verts.len, @sizeOf(f32)) catch return error.D3D11TooManyQuads;
    if (bytes_usize == 0) return;
    if (bytes_usize > std.math.maxInt(u32)) return error.D3D11TooManyQuads;
    const bytes: u32 = @intCast(bytes_usize);
    if (bytes > self.quad_capacity) try self.growQuadBuffer(bytes);
    const box = Box{ .left = 0, .top = 0, .front = 0, .right = bytes, .bottom = 1, .back = 1 };
    const update = method(self.context.?, 48, *const fn (*anyopaque, *anyopaque, u32, ?*const Box, ?*const anyopaque, u32, u32) callconv(.winapi) void);
    update(self.context.?, self.quad_buffer.?, 0, &box, @ptrCast(verts.ptr), 0, 0);
}

pub fn growQuadBuffer(self: *Backend, required: u32) !void {
    var capacity = self.quad_capacity;
    while (capacity < required) {
        if (capacity > std.math.maxInt(u32) / 2) return error.D3D11TooManyQuads;
        capacity *= 2;
    }
    const desc = BufferDesc{
        .byte_width = capacity,
        .usage = d3d11_usage_default,
        .bind_flags = d3d11_bind_shader_resource,
        .cpu_access_flags = 0,
        .misc_flags = d3d11_misc_buffer_structured,
        .structure_byte_stride = r.floats_per_quad * @sizeOf(f32),
    };
    const create_buffer = method(self.device.?, 3, *const fn (*anyopaque, *const BufferDesc, ?*const SubresourceData, *?*anyopaque) callconv(.winapi) i32);
    var buffer: ?*anyopaque = null;
    if (create_buffer(self.device.?, &desc, null, &buffer) < 0) return error.D3D11QuadBufferFailed;
    const create_view = method(self.device.?, 7, *const fn (*anyopaque, *anyopaque, ?*const anyopaque, *?*anyopaque) callconv(.winapi) i32);
    var view: ?*anyopaque = null;
    if (create_view(self.device.?, buffer.?, null, &view) < 0) {
        release(buffer);
        return error.D3D11QuadViewFailed;
    }
    release(self.quad_view);
    release(self.quad_buffer);
    self.quad_buffer = buffer;
    self.quad_view = view;
    self.quad_capacity = capacity;
}

pub fn bindPipeline(self: *Backend, rr: *r.Renderer) void {
    const viewport = Viewport{
        .top_left_x = 0,
        .top_left_y = 0,
        .width = @floatFromInt(self.width),
        .height = @floatFromInt(self.height),
        .min_depth = 0,
        .max_depth = 1,
    };
    self.setBaseQuad(0);

    const set_viewport = method(self.context.?, 44, *const fn (*anyopaque, u32, *const Viewport) callconv(.winapi) void);
    set_viewport(self.context.?, 1, &viewport);
    const set_targets = method(self.context.?, 33, *const fn (*anyopaque, u32, *const ?*anyopaque, ?*anyopaque) callconv(.winapi) void);
    const targets = [1]?*anyopaque{self.render_target.?};
    set_targets(self.context.?, 1, &targets[0], null);
    const set_ds = method(self.context.?, 36, *const fn (*anyopaque, ?*anyopaque, u32) callconv(.winapi) void);
    set_ds(self.context.?, null, 0);
    const set_rs = method(self.context.?, 43, *const fn (*anyopaque, ?*anyopaque) callconv(.winapi) void);
    set_rs(self.context.?, null);
    const set_blend = method(self.context.?, 35, *const fn (*anyopaque, ?*anyopaque, ?*const [4]f32, u32) callconv(.winapi) void);
    set_blend(self.context.?, self.blend_state, null, 0xffffffff);
    const topology = method(self.context.?, 24, *const fn (*anyopaque, u32) callconv(.winapi) void);
    topology(self.context.?, d3d11_primitive_topology_triangle_list);
    const set_vs = method(self.context.?, 11, *const fn (*anyopaque, ?*anyopaque, ?*const ?*anyopaque, u32) callconv(.winapi) void);
    set_vs(self.context.?, self.vertex_shader, null, 0);
    const set_ps = method(self.context.?, 9, *const fn (*anyopaque, ?*anyopaque, ?*const ?*anyopaque, u32) callconv(.winapi) void);
    set_ps(self.context.?, self.pixel_shader, null, 0);

    const q_views = [1]?*anyopaque{self.quad_view.?};
    const set_vs_views = method(self.context.?, 25, *const fn (*anyopaque, u32, u32, *const ?*anyopaque) callconv(.winapi) void);
    set_vs_views(self.context.?, 0, 1, &q_views[0]);
    const ps_views = [1]?*anyopaque{self.glyph_view.?};
    const set_ps_views = method(self.context.?, 8, *const fn (*anyopaque, u32, u32, *const ?*anyopaque) callconv(.winapi) void);
    set_ps_views(self.context.?, 1, 1, &ps_views[0]);
    const samplers = [1]?*anyopaque{self.image_sampler.?};
    const set_samplers = method(self.context.?, 10, *const fn (*anyopaque, u32, u32, *const ?*anyopaque) callconv(.winapi) void);
    set_samplers(self.context.?, 0, 1, &samplers[0]);
    const constants_buffer = [1]?*anyopaque{self.frame_buffer.?};
    const set_constants = method(self.context.?, 7, *const fn (*anyopaque, u32, u32, *const ?*anyopaque) callconv(.winapi) void);
    set_constants(self.context.?, 0, 1, &constants_buffer[0]);
    const set_ps_constants = method(self.context.?, 16, *const fn (*anyopaque, u32, u32, *const ?*anyopaque) callconv(.winapi) void);
    set_ps_constants(self.context.?, 0, 1, &constants_buffer[0]);
    _ = rr;
}

pub fn restore2DPipeline(self: *Backend) void {
    const viewport = Viewport{
        .top_left_x = 0,
        .top_left_y = 0,
        .width = @floatFromInt(self.width),
        .height = @floatFromInt(self.height),
        .min_depth = 0,
        .max_depth = 1,
    };
    const set_viewport = method(self.context.?, 44, *const fn (*anyopaque, u32, *const Viewport) callconv(.winapi) void);
    set_viewport(self.context.?, 1, &viewport);
    const set_targets = method(self.context.?, 33, *const fn (*anyopaque, u32, *const ?*anyopaque, ?*anyopaque) callconv(.winapi) void);
    const targets = [1]?*anyopaque{self.render_target.?};
    set_targets(self.context.?, 1, &targets[0], null);
    const set_ds = method(self.context.?, 36, *const fn (*anyopaque, ?*anyopaque, u32) callconv(.winapi) void);
    set_ds(self.context.?, null, 0);
    const set_rs = method(self.context.?, 43, *const fn (*anyopaque, ?*anyopaque) callconv(.winapi) void);
    set_rs(self.context.?, null);
    const set_vs = method(self.context.?, 11, *const fn (*anyopaque, ?*anyopaque, ?*const ?*anyopaque, u32) callconv(.winapi) void);
    set_vs(self.context.?, self.vertex_shader, null, 0);
    const set_ps = method(self.context.?, 9, *const fn (*anyopaque, ?*anyopaque, ?*const ?*anyopaque, u32) callconv(.winapi) void);
    set_ps(self.context.?, self.pixel_shader, null, 0);
}

pub fn setBaseQuad(self: *Backend, base_quad: u32) void {
    const constants = FrameConstants{
        .viewport = .{ @floatFromInt(self.width), @floatFromInt(self.height) },
        .base_quad = base_quad,
        .padding = 0,
    };
    const update = method(self.context.?, 48, *const fn (*anyopaque, *anyopaque, u32, ?*const Box, ?*const anyopaque, u32, u32) callconv(.winapi) void);
    update(self.context.?, self.frame_buffer.?, 0, null, &constants, 0, 0);
}

pub fn uploadGlyphAtlas(self: *Backend, op: r.Op, stage: []const u8) !void {
    const width: usize = op.w;
    const height: usize = op.h;
    const byte_count = std.math.mul(usize, width, height) catch return error.D3D11InvalidAtlasUpload;
    if (width == 0 or height == 0 or op.off > stage.len or byte_count > stage.len - op.off) return error.D3D11InvalidAtlasUpload;
    const box = Box{
        .left = op.x,
        .top = op.y,
        .front = 0,
        .right = op.x + op.w,
        .bottom = op.y + op.h,
        .back = 1,
    };
    const update = method(self.context.?, 48, *const fn (*anyopaque, *anyopaque, u32, ?*const Box, ?*const anyopaque, u32, u32) callconv(.winapi) void);
    update(self.context.?, self.glyph_texture.?, 0, &box, @ptrCast(stage.ptr + op.off), op.w, @intCast(byte_count));
}

pub fn releaseImages(self: *Backend, rr: *r.Renderer) void {
    for (rr.freed.items) |gone| {
        var i: usize = 0;
        while (i < self.images.items.len) {
            if (self.images.items[i].source == gone) {
                release(self.images.items[i].view);
                release(self.images.items[i].texture);
                _ = self.images.swapRemove(i);
            } else i += 1;
        }
    }
    rr.freed.clearRetainingCapacity();
}

pub fn imageView(self: *Backend, image: *r.Image) !?*anyopaque {
    if (image.w <= 0 or image.h <= 0) return null;
    const row_bytes = std.math.mul(usize, @intCast(image.w), 4) catch return error.D3D11InvalidImage;
    const required = std.math.mul(usize, row_bytes, @intCast(image.h)) catch return error.D3D11InvalidImage;
    for (self.images.items) |*cached| {
        if (cached.source == image and cached.id == image.id and cached.w == image.w and cached.h == image.h) return cached.view;
    }
    if (image.bgra.len < required) {
        image.uploaded = false;
        return null;
    }

    var stale: ?usize = null;
    for (self.images.items, 0..) |*cached, i| {
        if (cached.source == image) {
            if (cached.w == image.w and cached.h == image.h) {
                const update = method(self.context.?, 48, *const fn (*anyopaque, *anyopaque, u32, ?*const Box, ?*const anyopaque, u32, u32) callconv(.winapi) void);
                update(self.context.?, cached.texture, 0, null, image.bgra.ptr, @intCast(row_bytes), @intCast(required));
                cached.id = image.id;
                image.uploaded = true;
                return cached.view;
            }
            stale = i;
            break;
        }
    }
    if (stale) |i| {
        release(self.images.items[i].view);
        release(self.images.items[i].texture);
        _ = self.images.swapRemove(i);
    }
    const desc = Texture2DDesc{
        .width = @intCast(image.w),
        .height = @intCast(image.h),
        .mip_levels = 1,
        .array_size = 1,
        .format = dxgi_format_b8g8r8a8_unorm,
        .sample_desc = .{ .count = 1, .quality = 0 },
        .usage = d3d11_usage_default,
        .bind_flags = d3d11_bind_shader_resource,
        .cpu_access_flags = 0,
        .misc_flags = 0,
    };
    const initial = SubresourceData{
        .data = image.bgra.ptr,
        .row_pitch = @intCast(row_bytes),
        .slice_pitch = @intCast(required),
    };
    const create_texture = method(self.device.?, 5, *const fn (*anyopaque, *const Texture2DDesc, ?*const SubresourceData, *?*anyopaque) callconv(.winapi) i32);
    var texture: ?*anyopaque = null;
    if (create_texture(self.device.?, &desc, &initial, &texture) < 0) return error.D3D11ImageTextureFailed;
    errdefer release(texture);
    const create_view = method(self.device.?, 7, *const fn (*anyopaque, *anyopaque, ?*const anyopaque, *?*anyopaque) callconv(.winapi) i32);
    var view: ?*anyopaque = null;
    if (create_view(self.device.?, texture.?, null, &view) < 0) return error.D3D11ImageViewFailed;
    errdefer release(view);
    try self.images.append(self.a, .{
        .source = image,
        .id = image.id,
        .w = image.w,
        .h = image.h,
        .texture = texture.?,
        .view = view.?,
    });
    image.uploaded = true;
    return view.?;
}
