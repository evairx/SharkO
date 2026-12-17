const w = @import("../win32.zig");
const r = @import("../renderer.zig");

pub const Guid = extern struct {
    data1: u32,
    data2: u16,
    data3: u16,
    data4: [8]u8,
};

pub const Rational = extern struct {
    numerator: u32,
    denominator: u32,
};

pub const ModeDesc = extern struct {
    width: u32,
    height: u32,
    refresh_rate: Rational,
    format: u32,
    scanline_ordering: u32,
    scaling: u32,
};

pub const SampleDesc = extern struct { count: u32, quality: u32 };

pub const SwapChainDesc = extern struct {
    buffer_desc: ModeDesc,
    sample_desc: SampleDesc,
    buffer_usage: u32,
    buffer_count: u32,
    output_window: w.HWND,
    windowed: i32,
    swap_effect: u32,
    flags: u32,
};

pub const SwapChainDesc1 = extern struct {
    width: u32,
    height: u32,
    format: u32,
    stereo: i32,
    sample_desc: SampleDesc,
    buffer_usage: u32,
    buffer_count: u32,
    scaling: u32,
    swap_effect: u32,
    alpha_mode: u32,
    flags: u32,
};

pub const Texture2DDesc = extern struct {
    width: u32,
    height: u32,
    mip_levels: u32,
    array_size: u32,
    format: u32,
    sample_desc: SampleDesc,
    usage: u32,
    bind_flags: u32,
    cpu_access_flags: u32,
    misc_flags: u32,
};

pub const SubresourceData = extern struct {
    data: ?*const anyopaque,
    row_pitch: u32,
    slice_pitch: u32,
};

pub const BufferDesc = extern struct {
    byte_width: u32,
    usage: u32,
    bind_flags: u32,
    cpu_access_flags: u32,
    misc_flags: u32,
    structure_byte_stride: u32,
};

pub const BlendTargetDesc = extern struct {
    blend_enable: i32,
    src_blend: u32,
    dest_blend: u32,
    blend_op: u32,
    src_blend_alpha: u32,
    dest_blend_alpha: u32,
    blend_op_alpha: u32,
    write_mask: u8,
    padding: [3]u8 = .{ 0, 0, 0 },
};

pub const BlendDesc = extern struct {
    alpha_to_coverage_enable: i32,
    independent_blend_enable: i32,
    render_target: [8]BlendTargetDesc,
};

pub const SamplerDesc = extern struct {
    filter: u32,
    address_u: u32,
    address_v: u32,
    address_w: u32,
    mip_lod_bias: f32,
    max_anisotropy: u32,
    comparison_func: u32,
    border_color: [4]f32,
    min_lod: f32,
    max_lod: f32,
};

pub const Viewport = extern struct {
    top_left_x: f32,
    top_left_y: f32,
    width: f32,
    height: f32,
    min_depth: f32,
    max_depth: f32,
};

pub const FrameConstants = extern struct {
    viewport: [2]f32,
    base_quad: u32,
    padding: u32,
};

pub const DepthStencilOpDesc = extern struct {
    stencil_fail_op: u32 = 1,
    stencil_depth_fail_op: u32 = 1,
    stencil_pass_op: u32 = 1,
    stencil_func: u32 = 8,
};

pub const DepthStencilDesc = extern struct {
    depth_enable: i32 = 1,
    depth_write_mask: u32 = 1,
    depth_func: u32 = 2,
    stencil_enable: i32 = 0,
    stencil_read_mask: u8 = 0xff,
    stencil_write_mask: u8 = 0xff,
    pad: [2]u8 = .{ 0, 0 },
    front_face: DepthStencilOpDesc = .{},
    back_face: DepthStencilOpDesc = .{},
};

pub const RasterizerDesc = extern struct {
    fill_mode: u32 = 3,
    cull_mode: u32 = 1,
    front_counter_clockwise: i32 = 1,
    depth_bias: i32 = 0,
    depth_bias_clamp: f32 = 0,
    slope_scaled_depth_bias: f32 = 0,
    depth_clip_enable: i32 = 1,
    scissor_enable: i32 = 0,
    multisample_enable: i32 = 0,
    antialiased_line_enable: i32 = 0,
};

pub const MeshFrameConstants = extern struct {
    model: [16]f32,
    view_proj: [16]f32,
    light_alpha: [4]f32,
    fog: [4]f32,
    cam_pos: [4]f32,
    water: [4]f32,
    bones: [r.max_mesh_bones][16]f32,
};

pub const MeshMaterialConstants = extern struct {
    base_color: [4]f32,
    emissive_has_tex: [4]f32,
    params: [4]f32,
};

pub const Box = extern struct {
    left: u32,
    top: u32,
    front: u32,
    right: u32,
    bottom: u32,
    back: u32,
};

pub const ComObject = extern struct { vtable: [*]const *const anyopaque };

pub const CreateDevice = *const fn (
    ?*anyopaque,
    u32,
    ?*anyopaque,
    u32,
    ?[*]const u32,
    u32,
    u32,
    *?*anyopaque,
    *u32,
    *?*anyopaque,
) callconv(.winapi) i32;

pub const CompileShader = *const fn (
    *const anyopaque,
    usize,
    ?[*:0]const u8,
    ?*const anyopaque,
    ?*anyopaque,
    [*:0]const u8,
    [*:0]const u8,
    u32,
    u32,
    *?*anyopaque,
    *?*anyopaque,
) callconv(.winapi) i32;

pub const ImageResource = struct {
    source: *r.Image,
    id: u64,
    w: i32,
    h: i32,
    texture: *anyopaque,
    view: *anyopaque,
};

pub const GpuMaterialTex = struct {
    texture: ?*anyopaque = null,
    view: ?*anyopaque = null,
};

pub const GpuMesh = struct {
    source: *const r.MeshData,
    id: u64,
    vert_buffer: *anyopaque,
    vert_view: *anyopaque,
    index_buffer: *anyopaque,
    mat_textures: []GpuMaterialTex,
};

pub const AdapterDesc = extern struct {
    description: [128]u16,
    vendor_id: u32,
    device_id: u32,
    sub_sys_id: u32,
    revision: u32,
    dedicated_video_memory: usize,
    dedicated_system_memory: usize,
    shared_system_memory: usize,
    adapter_luid_low: u32,
    adapter_luid_high: i32,
};
