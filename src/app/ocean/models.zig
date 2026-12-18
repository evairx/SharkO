const std = @import("std");
const motor = @import("motor");
const models = @import("models");
const model3d = motor.model3d;

pub const SharkModel = struct {
    loaded: bool = false,
    gpu_uploaded: bool = false,
    cpu_released: bool = false,
    model: model3d.Model3D = undefined,
    pixels: i32 = 224,
    clip_swim: usize = 0,
    clip_fast: usize = 0,
    clip_turn_left: usize = 0,
    clip_turn_right: usize = 0,
    clip_idle: usize = 0,
    has_multi_clips: bool = false,
    jaw: ?JawRig = null,
};

pub const JawRig = struct {
    skin: usize,
    head_node: u32,
    rest: model3d.Mat4,
    inv_bind: model3d.Mat4,
};

pub fn jawRigOf(m: *const model3d.Model3D) ?JawRig {
    const jaw = m.spine_bones.jaw orelse return null;
    const head = m.spine_bones.head orelse return null;
    if (m.nodes[jaw].children.len != 0) return null;
    if (std.mem.indexOfScalar(u32, m.nodes[head].children, jaw) == null) return null;
    for (m.skin_joints, 0..) |joint, slot| {
        if (joint.node != jaw) continue;
        const n = m.nodes[jaw];
        return .{
            .skin = slot,
            .head_node = head,
            .rest = model3d.Mat4.fromTrs(n.rest_t, n.rest_r, n.rest_s),
            .inv_bind = joint.inv_bind,
        };
    }
    return null;
}

pub fn loadSharkModelNamed(a: std.mem.Allocator, name: []const u8, out: *SharkModel) void {
    const packed_model = models.find(name) orelse {
        out.loaded = false;
        return;
    };
    const t0 = motor.win32.clockNow();
    loadSharkModelPacked(a, packed_model, out);
    motor.devtrace.mark("modelo {s} cargado en {d} ms ({d} KB).", .{ name, motor.devtrace.msSince(t0), packed_model.size / 1024 });
}

pub const ModelJob = struct { name: []const u8, out: *SharkModel };

pub fn loadSharkModels(a: std.mem.Allocator, jobs: []const ModelJob) void {
    var threads: [8]?std.Thread = [_]?std.Thread{null} ** 8;
    for (jobs, 0..) |job, i| {
        threads[i] = std.Thread.spawn(.{}, loadSharkModelNamed, .{ a, job.name, job.out }) catch null;
    }
    for (jobs, 0..) |job, i| {
        if (threads[i]) |t| t.join() else loadSharkModelNamed(a, job.name, job.out);
    }
}

pub fn loadSharkModelPacked(a: std.mem.Allocator, packed_model: models.Packed, out: *SharkModel) void {
    const bytes = motor.packed_asset.inflate(a, packed_model.data, packed_model.size) catch {
        out.loaded = false;
        return;
    };
    defer a.free(bytes);
    loadSharkModelBytes(a, bytes, out);
}

pub fn loadSharkModelBytes(a: std.mem.Allocator, bytes: []const u8, out: *SharkModel) void {
    out.model = model3d.Model3D.loadGlb(a, bytes) catch {
        out.loaded = false;
        return;
    };
    out.loaded = true;
    out.clip_swim = out.model.findAnimation("Swim") orelse out.model.default_anim;
    out.clip_fast = out.model.findAnimation("SwimFast") orelse out.clip_swim;
    out.clip_turn_left = out.model.findAnimation("TurnLeft") orelse out.clip_swim;
    out.clip_turn_right = out.model.findAnimation("TurnRight") orelse out.clip_swim;
    out.clip_idle = out.model.findAnimation("IdleFloat") orelse out.clip_swim;
    out.has_multi_clips = out.model.animations.len > 1;
}

pub fn freeSharkModel(out: *SharkModel, a: std.mem.Allocator) void {
    if (out.loaded) out.model.deinit();
    out.* = .{};
    _ = a;
}
