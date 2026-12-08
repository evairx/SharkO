const std = @import("std");
const model3d = @import("../model3d.zig");

/// The sample shark lives outside the repo; tests skip when it is missing so CI
/// stays green on machines without the asset.
fn loadShark(alloc: std.mem.Allocator) !?[]u8 {
    const path = "C:\\Users\\akong\\OneDrive\\Escritorio\\shark-cute\\shark.glb";
    const file = std.fs.openFileAbsolute(path, .{}) catch return null;
    defer file.close();
    return try file.readToEndAlloc(alloc, 64 << 20);
}

test "loads the sample shark glb and animates it" {
    const a = std.testing.allocator;
    const bytes = (try loadShark(a)) orelse return error.SkipZigTest;
    defer a.free(bytes);

    var model = try model3d.Model3D.loadGlb(a, bytes);
    defer model.deinit();

    try std.testing.expect(model.vertexCount() > 5000);
    try std.testing.expect(model.triangleCount() > 10000);
    try std.testing.expect(model.materials.len >= 3);
    try std.testing.expect(model.skin_joints.len >= 9);
    try std.testing.expect(model.animations.len >= 1);
    try std.testing.expect(model.channels.len > 0);
    try std.testing.expect(model.duration > 0);

    var coloured = false;
    for (model.materials) |m| {
        if (m.has_texture and m.tex_w > 0 and m.owned_bgra.len > 0) coloured = true;
    }
    try std.testing.expect(coloured);

    const cam = model3d.Camera{
        .eye = .{ .x = 0, .y = 4.2, .z = 0.2 },
        .target = .{ .x = 0, .y = 0, .z = 0 },
        .up = .{ .x = 0, .y = 0, .z = 1 },
        .ortho = true,
        .ortho_half_h = 1.9,
    };

    const img_a = model.render(model3d.Mat4.identity(), cam, 0.0, 192, 160) orelse return error.NoRender;
    try std.testing.expect(img_a.w == 192 and img_a.h == 160);

    var opaque_pixels: usize = 0;
    var i: usize = 3;
    while (i < model.out_bgra.len) : (i += 4) {
        if (model.out_bgra[i] > 128) opaque_pixels += 1;
    }
    // The shark should cover a healthy chunk of the frame.
    try std.testing.expect(opaque_pixels > 1500);

    // Rendering at another animation time changes the silhouette but keeps the
    // buffer stable (no per-frame allocation growth).
    const img_b = model.render(model3d.Mat4.identity(), cam, model.duration * 0.5, 192, 160) orelse return error.NoRender;
    try std.testing.expect(img_b.w == 192);
    try std.testing.expect(model.out_bgra.len == 192 * 160 * 4);
}
