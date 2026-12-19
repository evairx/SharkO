const std = @import("std");
const motor = @import("motor");
const models_impl = @import("models.zig");
const easing = @import("easing.zig");
const intro_impl = @import("intro.zig");
const ocean_file = @import("../ocean.zig");
const gpu = motor.renderer;
const model3d = motor.model3d;
const shark_outline = motor.shark_outline;
const SharkModel = models_impl.SharkModel;
const mix = easing.mix;
const introPull = intro_impl.introPull;
const introStill = intro_impl.introStill;
const sharkPull = intro_impl.sharkPull;
const pickerScene = intro_impl.pickerScene;
const pickerHandoff = intro_impl.pickerHandoff;
const pullScale = intro_impl.pullScale;
const waterClarity = intro_impl.waterClarity;
const cam_z = ocean_file.cam_z;
const hero_elev_rad = ocean_file.hero_elev_rad;
const chase_lean = ocean_file.chase_lean;
const isGiant = ocean_file.isGiant;
const sharkMargins = ocean_file.sharkMargins;
const rgbaA = ocean_file.rgbaA;
const premul = ocean_file.premul;
const ModelKind = ocean_file.ModelKind;
const Shark = ocean_file.Shark;
const Ocean = ocean_file.Ocean;
const PaintCamera = ocean_file.PaintCamera;
const View = ocean_file.View;

pub fn selectSharkModel(ocean: *Ocean, kind: ModelKind) ?*SharkModel {
    if (kind == .whale and ocean.whale_model.loaded) return &ocean.whale_model;
    if (kind == .hammerhead and ocean.hammer_model.loaded) return &ocean.hammer_model;
    if (kind == .tiger and ocean.tiger_model.loaded) return &ocean.tiger_model;
    if (kind == .basking and ocean.basking_model.loaded) return &ocean.basking_model;
    if (ocean.shark_model.loaded) return &ocean.shark_model;
    if (ocean.hammer_model.loaded) return &ocean.hammer_model;
    if (ocean.tiger_model.loaded) return &ocean.tiger_model;
    if (ocean.basking_model.loaded) return &ocean.basking_model;
    if (ocean.whale_model.loaded) return &ocean.whale_model;
    return null;
}

pub fn sampleSharkBones(sm: *SharkModel, s: *const Shark, out: [][16]f32) usize {
    const count = sampleSharkClips(sm, s, out);
    if (sm.jaw) |jaw| {
        const posed = sm.model.globals[jaw.head_node].mul(jaw.rest).mul(model3d.Mat4.rotateX(-s.mouth)).mul(jaw.inv_bind);
        out[jaw.skin] = posed.m;
    }
    return count;
}

pub fn sampleSharkClips(sm: *SharkModel, s: *const Shark, out: [][16]f32) usize {
    if (!sm.has_multi_clips) {
        return sm.model.sampleBones(s.stroke_phase, out);
    }

    const swim_dur = sm.model.clipDuration(sm.clip_swim);
    const fast_dur = sm.model.clipDuration(sm.clip_fast);
    const idle_dur = sm.model.clipDuration(sm.clip_idle);
    const turn_clip = if (s.turn_blend >= 0) sm.clip_turn_left else sm.clip_turn_right;
    const turn_dur = sm.model.clipDuration(turn_clip);

    const turn_w = @min(@abs(s.turn_blend) * 0.88, 0.88);
    const rem_w = @max(0.06, 1.0 - turn_w);
    const fast_w = rem_w * s.fast_blend;
    const idle_w = rem_w * (1.0 - s.fast_blend) * s.idle_blend;
    const swim_w = @max(0.0, rem_w - fast_w - idle_w);

    const inputs = [_]model3d.ClipWeight{
        .{ .clip = sm.clip_swim, .time = @mod(s.stroke_phase * 0.5, 1.0) * swim_dur, .weight = swim_w },
        .{ .clip = sm.clip_fast, .time = @mod(s.stroke_phase * 0.5, 1.0) * fast_dur, .weight = fast_w },
        .{ .clip = sm.clip_idle, .time = @mod(s.stroke_phase, 1.0) * idle_dur, .weight = idle_w },
        .{ .clip = turn_clip, .time = @mod(s.stroke_phase / 3.0, 1.0) * turn_dur, .weight = turn_w },
    };
    return sm.model.sampleBlendedBonesWithFlex(&inputs, s.spine_bend, s.spine_pitch, out);
}

pub fn sharkVisible(s: *const Shark, width: f32, height: f32, pull: f32) bool {
    if (s.life != .active) return false;
    const m = sharkMargins(isGiant(s.model_kind));
    const k = pullScale(cam_z - s.depth_z, pull);
    const px = width * 0.5 + (s.x - width * 0.5) * k;
    const py = height * 0.5 + (s.y - height * 0.5) * k;
    return px >= -m.x * k and px <= width + m.x * k and py >= -m.y * k and py <= height + m.y * k;
}

pub fn sharkModelMatrix(s: *const Shark, cam: *const PaintCamera, width: f32, height: f32) model3d.Mat4 {
    const dist = cam_z - s.depth_z;
    const vis_half_h = dist * cam.tan_half_fov;
    const vis_half_w = vis_half_h * cam.aspect;
    const nx = (s.x / width) * 2.0 - 1.0;
    const ny = 1.0 - (s.y / height) * 2.0;
    const wx = nx * vis_half_w;
    const wy = ny * vis_half_h;

    const ray_pitch = std.math.atan2(wy, dist);
    const is_giant = isGiant(s.model_kind);
    const elev_base: f32 = if (is_giant) 0.10 else if (s.follows_mouse) hero_elev_rad else 0.22;
    const ray_pitch_scale: f32 = if (is_giant) 0.35 else if (s.follows_mouse) 1.0 else 0.68;
    const elev_m = model3d.Mat4.rotateX(elev_base * @cos(s.pitch) + ray_pitch * ray_pitch_scale);
    const ray_yaw = std.math.atan2(wx, dist);

    const scale_m = model3d.Mat4.scaleUniform(s.size);
    const lean: f32 = if (is_giant) 0.08 else mix(0.12, chase_lean, s.follow_mix);
    const rot_z = model3d.Mat4.rotateZ(s.bank * lean);
    const rot_x = model3d.Mat4.rotateX(s.pitch);
    const rot_y = model3d.Mat4.rotateY(s.yaw - ray_yaw * (if (is_giant) @as(f32, 0.14) else 0.25));
    const trans = model3d.Mat4.translate(.{ .x = wx, .y = wy, .z = s.depth_z });
    const local_orient = model3d.Mat4.mul(rot_y, model3d.Mat4.mul(rot_x, model3d.Mat4.mul(rot_z, scale_m)));
    return model3d.Mat4.mul(trans, model3d.Mat4.mul(elev_m, local_orient));
}

pub fn sharkLiveFog(s: *const Shark, clarity: f32) f32 {
    const rest_fog = std.math.clamp(s.fog_amount - s.dz * 0.032, 0.01, 0.78);
    return 1.0 - (1.0 - rest_fog) * clarity;
}

pub fn meshFogBlend(fog: f32) f32 {
    return std.math.clamp(fog * 1.15 + 0.08, 0.0, 1.0);
}

pub fn paintSharkSilhouette(rr: *gpu.Renderer, view: View, ocean: *Ocean, slot: usize, s: *const Shark, alpha: f32) void {
    if (alpha < 0.004) return;
    const lean: f32 = if (isGiant(s.model_kind)) 0.08 else mix(0.12, chase_lean, s.follow_mix);
    var sil: shark_outline.Silhouette = undefined;
    if (!shark_outline.silhouette(&sil, .{
        .kind = @enumFromInt(@intFromEnum(s.model_kind)),
        .x = s.x,
        .y = s.y,
        .depth_z = s.depth_z,
        .yaw = s.yaw,
        .pitch = s.pitch,
        .bank = s.bank,
        .size = s.size,
        .follows_mouse = s.follows_mouse,
        .lean = lean,
    }, view.w, view.h, view.pull)) return;
    const clip = shark_outline.Clip{
        .x0 = @intFromFloat(@floor(view.x)),
        .y0 = @intFromFloat(@floor(view.y)),
        .x1 = @intFromFloat(@ceil(view.x + view.w)),
        .y1 = @intFromFloat(@ceil(view.y + view.h)),
    };
    const box = shark_outline.bounds(&sil, view.x, view.y, clip) orelse return;
    const si = &ocean.silhouettes[slot];
    if (!si.reserve(ocean.a, box.x1 - box.x0, box.y1 - box.y0)) return;
    @memset(si.buf, 0);
    const water = shark_outline.waterColorAt(sil.mid_v);
    const sink = SilhouetteSink{ .si = si, .x0 = box.x0, .y0 = box.y0, .color = .{ water[0] * alpha, water[1] * alpha, water[2] * alpha, alpha } };
    var scratch: [1024]f32 = undefined;
    shark_outline.cover(&sil, view.x, view.y, box, &scratch, &sink);
    si.serial +%= 1;
    si.img.id = silhouette_image_id | (@as(u64, slot) << 32) | si.serial;
    rr.drawImage(@floatFromInt(box.x0), @floatFromInt(box.y0), @floatFromInt(si.img.w), @floatFromInt(si.img.h), &si.img);
}

pub const silhouette_image_id: u64 = 0x5348 << 48;

pub const SilhouetteImage = struct {
    img: gpu.Image = .{},
    buf: []u8 = &.{},
    serial: u32 = 0,

    fn reserve(si: *SilhouetteImage, a: std.mem.Allocator, w: i32, h: i32) bool {
        if (w <= 0 or h <= 0) return false;
        if (w <= si.img.w and h <= si.img.h) return true;
        const nw = roomFor(@max(w, si.img.w));
        const nh = roomFor(@max(h, si.img.h));
        const buf = a.alloc(u8, @as(usize, @intCast(nw)) * @as(usize, @intCast(nh)) * 4) catch return false;
        if (si.buf.len != 0) a.free(si.buf);
        si.buf = buf;
        si.img = .{ .w = nw, .h = nh, .bgra = buf };
        return true;
    }

    fn roomFor(n: i32) i32 {
        return (n + @divTrunc(n, 4) + 31) & ~@as(i32, 31);
    }

    pub fn deinit(si: *SilhouetteImage, a: std.mem.Allocator) void {
        if (si.buf.len != 0) a.free(si.buf);
        si.* = .{};
    }
};

pub const SilhouetteSink = struct {
    si: *SilhouetteImage,
    x0: i32,
    y0: i32,
    color: [4]f32,

    pub fn row(self: *const SilhouetteSink, y: i32, x0: i32, cov: []const f32) void {
        const stride: usize = @intCast(self.si.img.w);
        const at = @as(usize, @intCast(y - self.y0)) * stride + @as(usize, @intCast(x0 - self.x0));
        const px = self.si.buf[at * 4 ..][0 .. cov.len * 4];
        for (cov, 0..) |c, i| {
            if (c <= 0) continue;
            const p = shark_outline.shade(self.color, c);
            px[i * 4 + 0] = p[2];
            px[i * 4 + 1] = p[1];
            px[i * 4 + 2] = p[0];
            px[i * 4 + 3] = p[3];
        }
    }
};

pub fn releaseSilhouettes(ocean: *Ocean) void {
    var any = false;
    for (&ocean.silhouettes) |*si| {
        if (si.buf.len != 0) {
            si.deinit(ocean.a);
            any = true;
        }
    }
    if (any) motor.devtrace.mark("las siluetas se fueron: solo quedan los tiburones 3D.", .{});
}

pub fn projectPoint(view: View, cam: *const PaintCamera, p: model3d.Vec3) ?struct { x: f32, y: f32, d: f32, k: f32 } {
    const d = cam.cam_eye.z - p.z;
    if (d < 0.5) return null;
    const k = view.focal() / d;
    return .{ .x = view.centerX() + p.x * k, .y = view.centerY() - p.y * k, .d = d, .k = k };
}

pub fn releaseUploadedCpuAssets(ocean: *Ocean) void {
    inline for (.{
        &ocean.shark_model,
        &ocean.hammer_model,
        &ocean.tiger_model,
        &ocean.basking_model,
        &ocean.whale_model,
    }) |sm| {
        if (sm.loaded and sm.gpu_uploaded and !sm.cpu_released) {
            sm.model.releaseCpuAssets();
            sm.cpu_released = true;
        }
    }
}

/// How much of one shark is drawn as a flat shadow and how much as the 3D model.
pub const SharkLayers = struct { outline: f32, mesh: f32 };

pub fn sharkLayers(ocean: *const Ocean, slot: usize, still: f32) SharkLayers {
    if (!pickerScene(&ocean.intro)) {
        return .{ .outline = @min(1.0, 2.0 * still), .mesh = @min(1.0, 2.0 * (1.0 - still)) };
    }
    // Behind the agent picker: the far sharks are dim shadows, a few near ones swim in 3D,
    // faded as if far away. After "Seleccionar" the shadows hand over to the 3D sharks.
    const h = pickerHandoff(&ocean.intro);
    if (slot < ocean_file.picker_mesh_from) {
        return .{ .outline = ocean_file.picker_shadow_alpha * (1 - h), .mesh = h };
    }
    return .{ .outline = 0, .mesh = mix(ocean_file.picker_mesh_alpha, 1.0, h) };
}

pub fn paintSharksRange(
    rr: *gpu.Renderer,
    x: f32,
    y: f32,
    width: f32,
    height: f32,
    ocean: *Ocean,
    cam: *const PaintCamera,
    scale: f32,
    start_idx: usize,
    end_idx: usize,
    clear_depth_first: bool,
) bool {
    const any_loaded = ocean.shark_model.loaded or
        ocean.hammer_model.loaded or
        ocean.tiger_model.loaded or
        ocean.basking_model.loaded or
        ocean.whale_model.loaded;
    if (!any_loaded or width <= 0 or height <= 0) return false;
    const end = @min(end_idx, ocean.sharks.len);
    if (start_idx >= end) return false;

    const pull = sharkPull(&ocean.intro);
    const view = View{ .x = x, .y = y, .w = width, .h = height, .pull = pull };
    const still = introStill(&ocean.intro);
    var outline_k: f32 = 0;
    var mesh_k: f32 = 0;
    for (start_idx..end) |slot| {
        const l = sharkLayers(ocean, slot, still);
        outline_k = @max(outline_k, l.outline);
        mesh_k = @max(mesh_k, l.mesh);
    }
    if (!rr.gpu_active and ocean.intro.phase == .loading) {
        for (ocean.sharks[start_idx..end], start_idx..) |*s, slot| {
            if (sharkVisible(s, width, height, pull)) paintSharkSilhouette(rr, view, ocean, slot, s, s.depth_alpha);
        }
        return false;
    }

    if (rr.gpu_active) {
        const clarity = waterClarity(pull);
        var vis_mask: u16 = 0;
        for (ocean.sharks[start_idx..end], 0..) |*s, idx| {
            if (sharkVisible(s, width, height, pull)) {
                vis_mask |= @as(u16, 1) << @intCast(idx);
            }
        }
        if (vis_mask == 0) {
            if (end == ocean.sharks.len) releaseUploadedCpuAssets(ocean);
            return false;
        }
        if (outline_k > 0) {
            for (ocean.sharks[start_idx..end], 0..) |*s, idx| {
                if ((vis_mask & (@as(u16, 1) << @intCast(idx))) == 0) continue;
                const l = sharkLayers(ocean, start_idx + idx, still);
                paintSharkSilhouette(rr, view, ocean, start_idx + idx, s, s.depth_alpha * l.outline);
            }
        } else if (!pickerScene(&ocean.intro)) {
            releaseSilhouettes(ocean);
        }
        if (mesh_k <= 0) return false;

        for (ocean.sharks[start_idx..end], 0..) |*s, idx| {
            if ((vis_mask & (@as(u16, 1) << @intCast(idx))) == 0) continue;
            const shadow_k = sharkLayers(ocean, start_idx + idx, still).mesh;
            if (shadow_k <= 0) continue;
            const dist = cam_z - s.depth_z;
            const k = pullScale(dist, pull);
            const persp_scale = (cam_z / dist) * s.size * k;
            const sh_rx = 72.0 * persp_scale * scale;
            const sh_ry = 22.0 * persp_scale * scale;
            const sx = x + width * 0.5 + (s.x - width * 0.5) * k + 6.0 * scale * k;
            const sy = y + height * 0.5 + (s.y - height * 0.5) * k + 38.0 * persp_scale * scale;
            const sh_alpha = 0.22 * (1.0 - s.fog_amount * 0.65) * s.depth_alpha * clarity * shadow_k;
            rr.radialGradientEx(
                sx - sh_rx,
                sy - sh_ry,
                sh_rx * 2.0,
                sh_ry * 2.0,
                .{},
                premul(rgbaA(0x010A16, sh_alpha)),
                .{ .r = 0, .g = 0, .b = 0, .a = 0 },
                0,
                0,
                sh_rx,
                sh_ry,
                -s.pitch * 0.5,
            );
        }

        var bones: [gpu.max_mesh_bones][16]f32 = undefined;
        var drew_any = false;
        for (ocean.sharks[start_idx..end], 0..) |*s, idx| {
            if ((vis_mask & (@as(u16, 1) << @intCast(idx))) == 0) continue;
            const shark_mesh_k = sharkLayers(ocean, start_idx + idx, still).mesh;
            if (shark_mesh_k <= 0) continue;
            const sm = selectSharkModel(ocean, s.model_kind) orelse continue;
            const gpu_mesh = sm.model.ensureGpuMesh() orelse continue;

            const model_mat = sharkModelMatrix(s, cam, width, height);
            const bone_count = sampleSharkBones(sm, s, &bones);

            rr.drawMesh(.{
                .mesh = gpu_mesh,
                .model_mat = model_mat.m,
                .view_proj = cam.view_proj.m,
                .cam_pos = .{ cam.cam_eye.x, cam.cam_eye.y, cam.cam_eye.z },
                .light_dir = .{ 0.30, 0.85, 0.42 },
                .fog_rgb = .{ 0.022, 0.155, 0.285 },
                .fog_amount = sharkLiveFog(s, clarity),
                .alpha = s.depth_alpha * shark_mesh_k,
                .time = ocean.time,
                .viewport_x = x,
                .viewport_y = y,
                .viewport_w = width,
                .viewport_h = height,
                .clear_depth = clear_depth_first and !drew_any,
                .uploaded_flag = &sm.gpu_uploaded,
            }, bones[0..bone_count]);
            drew_any = true;
        }

        if (end == ocean.sharks.len) releaseUploadedCpuAssets(ocean);
        return drew_any;
    }

    if (rr.be_info.driver.len == 0 or start_idx > 0) return false;

    const sm = selectSharkModel(ocean, .cute) orelse return false;
    const cpu_cam = model3d.Camera{
        .eye = .{ .x = 3.6, .y = 3.0, .z = -2.8 },
        .target = .{ .x = 0, .y = 0.02, .z = 0.15 },
        .up = .{ .x = 0, .y = 1, .z = 0 },
        .ortho = true,
        .ortho_half_h = 1.6,
    };
    _ = sm.model.renderMode(model3d.Mat4.identity(), cpu_cam, ocean.time * 1.1, sm.pixels, sm.pixels, .color);
    const body = &sm.model.render_image;
    if (body.bgra.len == 0) return false;

    for (&ocean.sharks) |*s| {
        if (!sharkVisible(s, width, height, 0)) continue;
        const box = 144 * s.size * scale;
        const cx = x + s.x;
        const cy = y + s.y;
        rr.drawImageRotatedAlpha(cx - box * 0.5, cy - box * 0.5, box, box, body, -s.pitch, s.depth_alpha);
    }
    return true;
}
