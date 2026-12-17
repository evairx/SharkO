const std = @import("std");
const model3d = @import("../model3d.zig");
const math = @import("math.zig");
const Mat4 = model3d.Mat4;
const Channel = model3d.Channel;
const ClipWeight = model3d.ClipWeight;
const Model3D = model3d.Model3D;
const slerp4 = math.slerp4;

pub fn sampleBones(self: *Model3D, time: f32, out: [][16]f32) usize {
    if (self.skin_joints.len == 0) return 0;
    self.updateNodeGlobals(time);
    self.computeSkinMats();
    const count = @min(self.skin_joints.len, out.len);
    for (0..count) |i| out[i] = self.skin_mats[i].m;
    return count;
}

pub fn sampleBlendedBones(self: *Model3D, inputs: []const ClipWeight, out: [][16]f32) usize {
    return self.sampleBlendedBonesWithBend(inputs, 0.0, out);
}

pub fn sampleBlendedBonesWithBend(self: *Model3D, inputs: []const ClipWeight, spine_bend: f32, out: [][16]f32) usize {
    return self.sampleBlendedBonesWithFlex(inputs, spine_bend, 0.0, out);
}

pub fn sampleBlendedBonesWithFlex(self: *Model3D, inputs: []const ClipWeight, yaw_bend: f32, pitch_bend: f32, out: [][16]f32) usize {
    if (self.skin_joints.len == 0) return 0;
    if (self.animations.len == 0 or self.pose_accum.len != self.nodes.len) {
        return self.sampleBones(0, out);
    }

    var total_w: f32 = 0;
    for (inputs) |inp| {
        if (inp.clip < self.animations.len and inp.weight > 0.0005) {
            total_w += inp.weight;
        }
    }
    if (total_w <= 0.0005) {
        return self.sampleBones(0, out);
    }
    const inv_total = 1.0 / total_w;

    for (self.pose_accum) |*pa| pa.* = .{};

    for (inputs) |inp| {
        if (inp.clip >= self.animations.len or inp.weight <= 0.0005) continue;
        const w = inp.weight * inv_total;
        const clip = self.animations[inp.clip];
        for (clip.channels) |ch| {
            if (ch.node >= self.nodes.len) continue;
            const v = sampleChannelWithDur(ch, clip.duration, inp.time);
            const acc = &self.pose_accum[ch.node];
            switch (ch.path) {
                .translation => {
                    acc.t.x += v[0] * w;
                    acc.t.y += v[1] * w;
                    acc.t.z += v[2] * w;
                    acc.wt += w;
                },
                .scale => {
                    acc.s.x += v[0] * w;
                    acc.s.y += v[1] * w;
                    acc.s.z += v[2] * w;
                    acc.ws += w;
                },
                .rotation => {
                    var qx = v[0];
                    var qy = v[1];
                    var qz = v[2];
                    var qw = v[3];
                    if (acc.wr > 0) {
                        const dot_q = acc.r.x * qx + acc.r.y * qy + acc.r.z * qz + acc.r.w * qw;
                        if (dot_q < 0) {
                            qx = -qx;
                            qy = -qy;
                            qz = -qz;
                            qw = -qw;
                        }
                    }
                    acc.r.x += qx * w;
                    acc.r.y += qy * w;
                    acc.r.z += qz * w;
                    acc.r.w += qw * w;
                    acc.wr += w;
                },
            }
        }
    }

    for (self.nodes, 0..) |*n, ni| {
        const acc = self.pose_accum[ni];
        if (acc.wt > 0) {
            const rem = @max(0.0, 1.0 - acc.wt);
            n.t = .{
                .x = acc.t.x + n.rest_t.x * rem,
                .y = acc.t.y + n.rest_t.y * rem,
                .z = acc.t.z + n.rest_t.z * rem,
            };
        } else {
            n.t = n.rest_t;
        }
        if (acc.ws > 0) {
            const rem = @max(0.0, 1.0 - acc.ws);
            n.s = .{
                .x = acc.s.x + n.rest_s.x * rem,
                .y = acc.s.y + n.rest_s.y * rem,
                .z = acc.s.z + n.rest_s.z * rem,
            };
        } else {
            n.s = n.rest_s;
        }
        if (acc.wr > 0) {
            const rem = @max(0.0, 1.0 - acc.wr);
            var rx = acc.r.x;
            var ry = acc.r.y;
            var rz = acc.r.z;
            var rw = acc.r.w;
            if (rem > 0.0005) {
                const dot_q = rx * n.rest_r.x + ry * n.rest_r.y + rz * n.rest_r.z + rw * n.rest_r.w;
                const sign: f32 = if (dot_q < 0) -1.0 else 1.0;
                rx += n.rest_r.x * sign * rem;
                ry += n.rest_r.y * sign * rem;
                rz += n.rest_r.z * sign * rem;
                rw += n.rest_r.w * sign * rem;
            }
            const len = @sqrt(rx * rx + ry * ry + rz * rz + rw * rw);
            if (len > 1e-8) {
                const inv = 1.0 / len;
                n.r = .{ .x = rx * inv, .y = ry * inv, .z = rz * inv, .w = rw * inv };
            } else {
                n.r = n.rest_r;
            }
        } else {
            n.r = n.rest_r;
        }
    }

    for (self.globals) |*g| g.* = Mat4.identity();
    for (self.roots) |r| {
        if (r < self.nodes.len) self.computeGlobalBent(r, Mat4.identity(), yaw_bend, pitch_bend);
    }
    self.computeSkinMats();
    const count = @min(self.skin_joints.len, out.len);
    for (0..count) |i| out[i] = self.skin_mats[i].m;
    return count;
}

pub fn spineFlexWeight(self: *const Model3D, node_idx: u32) f32 {
    const sb = self.spine_bones;
    if (sb.neck != null and sb.neck.? == node_idx) return 0.16;
    if (sb.spine_1 != null and sb.spine_1.? == node_idx) return -0.11;
    if (sb.spine_2 != null and sb.spine_2.? == node_idx) return -0.13;
    if (sb.spine_3 != null and sb.spine_3.? == node_idx) return -0.14;
    if (sb.spine_4 != null and sb.spine_4.? == node_idx) return -0.13;
    if (sb.tail_1 != null and sb.tail_1.? == node_idx) return -0.11;
    if (sb.tail_2 != null and sb.tail_2.? == node_idx) return -0.08;
    return 0;
}

pub fn computeGlobalBent(self: *Model3D, node_idx: u32, parent: Mat4, yaw_bend: f32, pitch_bend: f32) void {
    if (node_idx >= self.nodes.len) return;
    const n = self.nodes[node_idx];
    const local = Mat4.fromTrs(n.t, n.r, n.s);
    var global = Mat4.mul(parent, local);
    if (@abs(yaw_bend) >= 0.001 or @abs(pitch_bend) >= 0.001) {
        const w = self.spineFlexWeight(node_idx);
        if (w != 0) {
            const px = global.m[12];
            const py = global.m[13];
            const pz = global.m[14];
            var rot = Mat4.identity();
            if (@abs(yaw_bend) >= 0.001) rot = Mat4.mul(rot, Mat4.rotateY(yaw_bend * w));
            if (@abs(pitch_bend) >= 0.001) rot = Mat4.mul(rot, Mat4.rotateX(pitch_bend * w * 0.72));
            const to_origin = Mat4.translate(.{ .x = -px, .y = -py, .z = -pz });
            const from_origin = Mat4.translate(.{ .x = px, .y = py, .z = pz });
            global = Mat4.mul(from_origin, Mat4.mul(rot, Mat4.mul(to_origin, global)));
        }
    }
    self.globals[node_idx] = global;
    for (n.children) |c| self.computeGlobalBent(c, global, yaw_bend, pitch_bend);
}

pub fn sampleChannelWithDur(ch: Channel, duration: f32, time: f32) [4]f32 {
    const n = ch.times.len;
    if (n == 0) return .{ 0, 0, 0, 0 };
    const t = if (duration > 0) @mod(time, duration) else 0;
    var lo: usize = 0;
    var hi: usize = n - 1;
    while (lo + 1 < hi) {
        const mid = lo + (hi - lo) / 2;
        if (ch.times[mid] <= t) lo = mid else hi = mid;
    }
    const i = if (lo + 1 < n and ch.times[lo + 1] < t) lo + 1 else lo;
    const c = ch.components;
    if (i + 1 >= n or ch.step) {
        const o = i * c;
        return .{ ch.values[o], ch.values[o + 1], ch.values[o + 2], if (c == 4) ch.values[o + 3] else 0 };
    }
    const t0 = ch.times[i];
    const t1 = ch.times[i + 1];
    const f = if (t1 > t0) std.math.clamp((t - t0) / (t1 - t0), 0, 1) else 0;
    const o0 = i * c;
    const o1 = (i + 1) * c;
    if (ch.path == .rotation) {
        return slerp4(
            .{ ch.values[o0], ch.values[o0 + 1], ch.values[o0 + 2], ch.values[o0 + 3] },
            .{ ch.values[o1], ch.values[o1 + 1], ch.values[o1 + 2], ch.values[o1 + 3] },
            f,
        );
    }
    return .{
        ch.values[o0] + (ch.values[o1] - ch.values[o0]) * f,
        ch.values[o0 + 1] + (ch.values[o1 + 1] - ch.values[o0 + 1]) * f,
        ch.values[o0 + 2] + (ch.values[o1 + 2] - ch.values[o0 + 2]) * f,
        0,
    };
}

pub fn updateNodeGlobals(self: *Model3D, time: f32) void {
    for (self.nodes) |*n| {
        n.t = n.rest_t;
        n.r = n.rest_r;
        n.s = n.rest_s;
    }
    for (self.channels) |ch| {
        if (ch.node >= self.nodes.len) continue;
        const v = sampleChannelWithDur(ch, self.duration, time);
        const n = &self.nodes[ch.node];
        switch (ch.path) {
            .translation => n.t = .{ .x = v[0], .y = v[1], .z = v[2] },
            .rotation => n.r = .{ .x = v[0], .y = v[1], .z = v[2], .w = v[3] },
            .scale => n.s = .{ .x = v[0], .y = v[1], .z = v[2] },
        }
    }
    for (self.globals) |*g| g.* = Mat4.identity();
    for (self.roots) |r| {
        if (r < self.nodes.len) self.computeGlobal(r, Mat4.identity());
    }
}

pub fn computeGlobal(self: *Model3D, node_idx: u32, parent: Mat4) void {
    if (node_idx >= self.nodes.len) return;
    const n = self.nodes[node_idx];
    const local = Mat4.fromTrs(n.t, n.r, n.s);
    const global = Mat4.mul(parent, local);
    self.globals[node_idx] = global;
    for (n.children) |c| self.computeGlobal(c, global);
}

pub fn computeSkinMats(self: *Model3D) void {
    for (self.skin_joints, 0..) |j, i| {
        const g = if (j.node < self.globals.len) self.globals[j.node] else Mat4.identity();
        self.skin_mats[i] = Mat4.mul(g, j.inv_bind);
    }
}
