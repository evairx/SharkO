const std = @import("std");
const model3d = @import("../model3d.zig");
const Vec3 = model3d.Vec3;
const Quat = model3d.Quat;
const Mat4 = model3d.Mat4;
const Vertex = model3d.Vertex;
const Joint = model3d.Joint;

pub fn getField(v: std.json.Value, key: []const u8) ?std.json.Value {
    if (v != .object) return null;
    return v.object.get(key);
}

pub fn intField(v: std.json.Value, key: []const u8) ?i64 {
    const f = getField(v, key) orelse return null;
    return switch (f) {
        .integer => f.integer,
        .float => @intFromFloat(f.float),
        else => null,
    };
}

pub fn vec3From(v: std.json.Value) Vec3 {
    if (v != .array) return .{};
    const it = v.array.items;
    return .{
        .x = if (it.len > 0) asF32(it[0]) else 0,
        .y = if (it.len > 1) asF32(it[1]) else 0,
        .z = if (it.len > 2) asF32(it[2]) else 0,
    };
}

pub fn vec4From(v: std.json.Value) [4]f32 {
    if (v != .array) return .{ 1, 1, 1, 1 };
    const it = v.array.items;
    return .{
        if (it.len > 0) asF32(it[0]) else 1,
        if (it.len > 1) asF32(it[1]) else 1,
        if (it.len > 2) asF32(it[2]) else 1,
        if (it.len > 3) asF32(it[3]) else 1,
    };
}

pub fn quatFrom(v: std.json.Value) Quat {
    if (v != .array) return .{};
    const it = v.array.items;
    return .{
        .x = if (it.len > 0) asF32(it[0]) else 0,
        .y = if (it.len > 1) asF32(it[1]) else 0,
        .z = if (it.len > 2) asF32(it[2]) else 0,
        .w = if (it.len > 3) asF32(it[3]) else 1,
    };
}

pub fn asF32(v: std.json.Value) f32 {
    return switch (v) {
        .integer => @floatFromInt(v.integer),
        .float => @floatCast(v.float),
        else => 0,
    };
}

pub fn accessorCount(root: std.json.Value, index: usize) usize {
    const accs = getField(root, "accessors") orelse return 0;
    if (index >= accs.array.items.len) return 0;
    const acc = accs.array.items[index];
    const cnt = getField(acc, "count") orelse return 0;
    return @intCast(cnt.integer);
}

pub fn componentSize(component_type: i64) usize {
    return switch (component_type) {
        5120, 5121 => 1,
        5122, 5123 => 2,
        5125, 5126 => 4,
        else => 4,
    };
}

pub fn typeComponents(t: []const u8) usize {
    if (std.mem.eql(u8, t, "SCALAR")) return 1;
    if (std.mem.eql(u8, t, "VEC2")) return 2;
    if (std.mem.eql(u8, t, "VEC3")) return 3;
    if (std.mem.eql(u8, t, "VEC4")) return 4;
    if (std.mem.eql(u8, t, "MAT4")) return 16;
    return 1;
}

pub fn accessorView(root: std.json.Value, bin: []const u8, index: usize) ?struct { bytes: []const u8, stride: usize, component_type: i64, components: usize } {
    const accs = getField(root, "accessors") orelse return null;
    if (index >= accs.array.items.len) return null;
    const acc = accs.array.items[index];
    const bv_idx: usize = @intCast(intField(acc, "bufferView") orelse return null);
    const comp_type = intField(acc, "componentType") orelse return null;
    const type_str = (getField(acc, "type") orelse return null).string;
    const components = typeComponents(type_str);
    const views = getField(root, "bufferViews") orelse return null;
    if (bv_idx >= views.array.items.len) return null;
    const bv = views.array.items[bv_idx];
    const base_off: usize = @intCast(intField(bv, "byteOffset") orelse 0);
    const bv_len: usize = @intCast(intField(bv, "byteLength") orelse return null);
    const acc_off: usize = @intCast(intField(acc, "byteOffset") orelse 0);
    var stride: usize = 0;
    if (getField(bv, "byteStride")) |s| {
        if (s == .integer) stride = @intCast(s.integer);
    }
    if (stride == 0) stride = components * componentSize(comp_type);
    const start = base_off + acc_off;
    if (start > bin.len) return null;
    const end = @min(bin.len, base_off + bv_len);
    _ = end;
    return .{ .bytes = bin[start..], .stride = stride, .component_type = comp_type, .components = components };
}

pub fn bufferViewBytes(root: std.json.Value, bin: []const u8, index: usize) ?[]const u8 {
    const views = getField(root, "bufferViews") orelse return null;
    if (index >= views.array.items.len) return null;
    const bv = views.array.items[index];
    const base_off: usize = @intCast(intField(bv, "byteOffset") orelse 0);
    const bv_len: usize = @intCast(intField(bv, "byteLength") orelse return null);
    if (base_off + bv_len > bin.len) return null;
    return bin[base_off .. base_off + bv_len];
}

pub fn readAccessorFloats(root: std.json.Value, bin: []const u8, index: usize, out: []f32) !void {
    const view = accessorView(root, bin, index) orelse return;
    const count = accessorCount(root, index);
    const comps = view.components;
    var i: usize = 0;
    while (i < count and i * comps < out.len) : (i += 1) {
        var c: usize = 0;
        while (c < comps) : (c += 1) {
            const off = i * view.stride + c * componentSize(view.component_type);
            if (off + 4 > view.bytes.len) return;
            out[i * comps + c] = readComponent(view.component_type, view.bytes[off..]);
        }
    }
}

pub fn readComponent(comp_type: i64, bytes: []const u8) f32 {
    return switch (comp_type) {
        5126 => @bitCast(std.mem.readInt(u32, bytes[0..4], .little)),
        5125 => @floatFromInt(std.mem.readInt(u32, bytes[0..4], .little)),
        5123 => @floatFromInt(std.mem.readInt(u16, bytes[0..2], .little)),
        5121 => @floatFromInt(bytes[0]),
        5122 => @floatFromInt(std.mem.readInt(i16, bytes[0..2], .little)),
        5120 => @floatFromInt(@as(i8, @bitCast(bytes[0]))),
        else => 0,
    };
}

pub fn readAccessorVec3(root: std.json.Value, bin: []const u8, index: usize, out: []Vertex, comptime field: enum { pos, nrm }) !void {
    const view = accessorView(root, bin, index) orelse return;
    for (out, 0..) |*v, i| {
        const base = i * view.stride;
        if (base + 12 > view.bytes.len) return;
        const x = readComponent(view.component_type, view.bytes[base..]);
        const y = readComponent(view.component_type, view.bytes[base + 4 ..]);
        const z = readComponent(view.component_type, view.bytes[base + 8 ..]);
        if (field == .pos) v.pos = .{ x, y, z } else v.nrm = .{ x, y, z };
    }
}

pub fn readAccessorVec2(root: std.json.Value, bin: []const u8, index: usize, out: []Vertex) !void {
    const view = accessorView(root, bin, index) orelse return;
    for (out, 0..) |*v, i| {
        const base = i * view.stride;
        if (base + 8 > view.bytes.len) return;
        v.uv = .{ readComponent(view.component_type, view.bytes[base..]), readComponent(view.component_type, view.bytes[base + 4 ..]) };
    }
}

pub fn readAccessorJoints(root: std.json.Value, bin: []const u8, index: usize, out: []u16) !void {
    const view = accessorView(root, bin, index) orelse return;
    var i: usize = 0;
    while (i * 4 < out.len) : (i += 1) {
        const base = i * view.stride;
        if (base + 4 * componentSize(view.component_type) > view.bytes.len) return;
        var c: usize = 0;
        while (c < 4) : (c += 1) {
            const off = base + c * componentSize(view.component_type);
            out[i * 4 + c] = @intFromFloat(readComponent(view.component_type, view.bytes[off..]));
        }
    }
}

pub fn readAccessorIndices(root: std.json.Value, bin: []const u8, index: usize, out: []u32) !void {
    const view = accessorView(root, bin, index) orelse return;
    for (out, 0..) |*v, i| {
        const base = i * view.stride;
        v.* = @intFromFloat(readComponent(view.component_type, view.bytes[base..]));
    }
}

pub fn readAccessorMat4(root: std.json.Value, bin: []const u8, index: usize, joints: []Joint) !void {
    const view = accessorView(root, bin, index) orelse return;
    for (joints, 0..) |*j, i| {
        const base = i * view.stride;
        var m = Mat4{ .m = undefined };
        var k: usize = 0;
        while (k < 16) : (k += 1) {
            const off = base + k * 4;
            if (off + 4 > view.bytes.len) return;
            m.m[k] = readComponent(5126, view.bytes[off..]);
        }
        j.inv_bind = m;
    }
}
