const std = @import("std");
const motor = @import("motor");
const models_impl = @import("models.zig");
const intro_impl = @import("intro.zig");
const paint_sharks = @import("paint_sharks.zig");
const paint_impl = @import("paint.zig");
const ocean = @import("../ocean.zig");
const gpu = motor.renderer;
const shark_outline = motor.shark_outline;
const Color = gpu.Color;
const jawRigOf = models_impl.jawRigOf;
const loadSharkModels = models_impl.loadSharkModels;
const freeSharkModel = models_impl.freeSharkModel;
const kelpRefUnitsPerPx = paint_impl.kelpRefUnitsPerPx;
const kelpFartherFirst = paint_impl.kelpFartherFirst;
const rewindForFlight = intro_impl.rewindForFlight;
const spawnIntroParticle = intro_impl.spawnIntroParticle;
const SilhouetteImage = paint_sharks.SilhouetteImage;
const shark_count = ocean.shark_count;
const kelp_far_count = ocean.kelp_far_count;
const kelp_edge_count = ocean.kelp_edge_count;
const passby_kelp_count = ocean.passby_kelp_count;
const giant_clear_share = ocean.giant_clear_share;
const intro_travel = ocean.intro_travel;
const intro_particle_near = ocean.intro_particle_near;
const intro_particle_far = ocean.intro_particle_far;
const ocean_floor_depth = ocean.ocean_floor_depth;
const swimBand = ocean.swimBand;
const sharkBand = ocean.sharkBand;
const isGiant = ocean.isGiant;
const Species = ocean.Species;
const ModelKind = ocean.ModelKind;
const SwimStyle = ocean.SwimStyle;
const School = ocean.School;
const Kelp = ocean.Kelp;
const ViewRemap = ocean.ViewRemap;
const Ocean = ocean.Ocean;

pub fn rand(self: *Ocean) f32 {
    self.rng ^= self.rng << 13;
    self.rng ^= self.rng >> 17;
    self.rng ^= self.rng << 5;
    return @as(f32, @floatFromInt(self.rng & 0xFFFFFF)) / @as(f32, @floatFromInt(0xFFFFFF));
}

pub fn range(self: *Ocean, lo: f32, hi: f32) f32 {
    return lo + (hi - lo) * self.rand();
}

pub fn seedRng(self: *Ocean) void {
    const t1: u64 = @bitCast(motor.win32.clockNow());
    const t2: u64 = @truncate(@as(u128, @bitCast(std.time.nanoTimestamp())));
    const addr: u64 = @intFromPtr(self);
    var z: u64 = t1 ^ (t2 *% 0x9E37_79B9_7F4A_7C15) ^ (addr *% 0xBF58_476D_1CE4_E5B9);
    z = (z ^ (z >> 30)) *% 0xBF58_476D_1CE4_E5B9;
    z = (z ^ (z >> 27)) *% 0x94D0_49BB_1331_11EB;
    z = z ^ (z >> 31);
    const mixed: u32 = @truncate(z ^ (z >> 32));
    self.rng = if (mixed == 0) 0xA5A5_1337 else mixed;
}

pub fn pickSlotModel(self: *Ocean, species: Species) ModelKind {
    return switch (species) {
        .whale_shark => .whale,
        .curious => .cute,
        .mid_deep => .basking,
        .abyss_deep, .far_deep, .far_mid, .mid_ocean, .near_mid, .near_front => self.pickBackgroundKind(),
    };
}

pub fn pickBackgroundKind(self: *Ocean) ModelKind {
    const roll = self.rand();
    return if (roll < 0.40) .hammerhead else if (roll < 0.80) .tiger else .cute;
}

pub fn pickSlotSize(self: *Ocean, species: Species, kind: ModelKind) f32 {
    _ = kind;
    return switch (species) {
        .whale_shark => self.range(1.50, 1.72),
        .abyss_deep => self.range(0.34, 0.42),
        .far_deep => self.range(0.38, 0.45),
        .far_mid => self.range(0.42, 0.49),
        .mid_deep => self.range(1.08, 1.18),
        .mid_ocean => self.range(0.48, 0.54),
        .near_mid => self.range(0.50, 0.56),
        .near_front => self.range(0.51, 0.57),
        .curious => 0.53,
    };
}

pub fn pickSlotSpeed(self: *Ocean, species: Species, kind: ModelKind) f32 {
    _ = kind;
    return switch (species) {
        .whale_shark => self.range(0.38, 0.46),
        .abyss_deep => self.range(0.30, 0.36),
        .far_deep => self.range(0.38, 0.46),
        .far_mid => self.range(0.56, 0.66),
        .mid_deep => self.range(0.38, 0.46),
        .mid_ocean => self.range(1.00, 1.12),
        .near_mid => self.range(1.28, 1.44),
        .near_front => self.range(1.34, 1.48),
        .curious => 1.50,
    };
}

pub fn init(self: *Ocean, a: std.mem.Allocator, width: f32, height: f32) !void {
    self.a = a;
    self.width = width;
    self.height = height;
    self.silhouettes = [_]SilhouetteImage{.{}} ** shark_count;
    self.seedRng();
    try self.water.init(a);
    const t_models = motor.win32.clockNow();
    loadSharkModels(a, &.{
        .{ .name = "shark-cute", .out = &self.shark_model },
        .{ .name = "shark-martillo", .out = &self.hammer_model },
        .{ .name = "shark-tigre", .out = &self.tiger_model },
        .{ .name = "shark-peregrino", .out = &self.basking_model },
        .{ .name = "shark-ballena", .out = &self.whale_model },
    });
    motor.devtrace.mark("los 5 modelos, cargados a la vez, en {d} ms.", .{motor.devtrace.msSince(t_models)});
    if (self.basking_model.loaded) self.basking_model.jaw = jawRigOf(&self.basking_model.model);

    const specs = [_]struct {
        species: Species,
        depth_z: f32,
        fog: f32,
        alpha: f32,
        follow: bool,
    }{
        .{ .species = .abyss_deep, .depth_z = -15.5, .fog = 0.70, .alpha = 0.88, .follow = false },
        .{ .species = .whale_shark, .depth_z = -12.6, .fog = 0.66, .alpha = 0.96, .follow = false },
        .{ .species = .far_deep, .depth_z = -10.4, .fog = 0.58, .alpha = 0.92, .follow = false },
        .{ .species = .far_mid, .depth_z = -7.2, .fog = 0.47, .alpha = 0.95, .follow = false },
        .{ .species = .mid_deep, .depth_z = -4.2, .fog = 0.36, .alpha = 0.97, .follow = false },
        .{ .species = .mid_ocean, .depth_z = -1.6, .fog = 0.24, .alpha = 0.99, .follow = false },
        .{ .species = .near_mid, .depth_z = 0.6, .fog = 0.13, .alpha = 1.0, .follow = false },
        .{ .species = .near_front, .depth_z = 1.8, .fog = 0.07, .alpha = 1.0, .follow = false },
        .{ .species = .curious, .depth_z = 3.2, .fog = 0.02, .alpha = 1.0, .follow = true },
    };

    var sectors = [_]usize{ 0, 1, 2, 3, 4, 5, 6, 7, 8 };
    var si_shuf: usize = sectors.len;
    while (si_shuf > 1) {
        si_shuf -= 1;
        const j: usize = @intFromFloat(@floor(self.rand() * @as(f32, @floatFromInt(si_shuf + 1))));
        const pick = @min(j, si_shuf);
        const tmp = sectors[si_shuf];
        sectors[si_shuf] = sectors[pick];
        sectors[pick] = tmp;
    }
    const dir_parity: usize = if (self.rand() < 0.5) 0 else 1;

    for (specs, 0..) |spec, i| {
        const kind = self.pickSlotModel(spec.species);
        const is_giant = isGiant(kind);
        const facing_right = ((i + dir_parity) & 1) == 0;
        const speed_base = self.pickSlotSpeed(spec.species, kind);
        const size = self.pickSlotSize(spec.species, kind);

        const lane_z = spec.depth_z + self.range(-0.35, 0.35);
        const band = sharkBand(height, lane_z, size);
        const sec = sectors[i];
        const col: f32 = @floatFromInt(sec % 3);
        const row: f32 = @floatFromInt(sec / 3);
        const sx = ((col + self.range(0.18, 0.82)) / 3.0) * width;
        const sy = band.top + ((row + self.range(0.20, 0.80)) / 3.0) * (band.bottom - band.top);

        const exit_pad: f32 = if (is_giant) 440.0 else 280.0;
        const ex: f32 = if (facing_right) width + exit_pad else -exit_pad;
        const diag_span: f32 = if (is_giant) 95.0 else height * 0.48;
        const ey = std.math.clamp(sy + self.range(-diag_span, diag_span), band.top, band.bottom);
        const dx = ex - sx;
        const dy = ey - sy;
        const front_bias = @abs(dx) * (if (is_giant) @as(f32, 0.08) else 0.12);
        const hdist = @sqrt(dx * dx + front_bias * front_bias);
        const init_yaw = std.math.atan2(-dx, -front_bias);
        const init_pitch = std.math.clamp(std.math.atan2(-dy, @max(hdist, 80.0)), if (is_giant) @as(f32, -0.14) else -0.36, if (is_giant) @as(f32, 0.14) else 0.36);

        const style_roll = self.rand();
        const style: SwimStyle = if (is_giant)
            (if (style_roll < 0.72) .cruise else .arc_turn)
        else if (style_roll < 0.28)
            .cruise
        else if (style_roll < 0.54)
            .arc_turn
        else if (style_roll < 0.76)
            .weave
        else if (style_roll < 0.88)
            .burst_glide
        else
            .cruise;

        self.sharks[i] = .{
            .species = spec.species,
            .model_kind = kind,
            .style = style,
            .style_timer = if (is_giant) self.range(6.5, 11.5) else self.range(2.2, 5.4),
            .style_phase = self.range(0, std.math.tau),
            .turn_dir = if (self.rand() < 0.5) 1.0 else -1.0,
            .cruise_speed_mul = self.range(0.88, 1.14),
            .x = sx,
            .y = sy,
            .lane_z = lane_z,
            .clear_of_input = is_giant and self.rand() < giant_clear_share,
            .dz = self.range(-0.25, 0.25),
            .depth_z = spec.depth_z,
            .yaw = init_yaw,
            .pitch = init_pitch,
            .speed = speed_base * 160.0,
            .base_speed = speed_base,
            .size = size,
            .fog_amount = spec.fog,
            .depth_alpha = spec.alpha,
            .follows_mouse = spec.follow,
            .wag_phase = self.range(0, std.math.tau),
            .stroke_phase = self.range(0.0, 3.0),
            .orbit_dir = if (self.rand() < 0.5) -1.0 else 1.0,
            .target_x = ex,
            .target_y = ey,
            .target_dz = self.range(-0.35, 0.35),
            .target_timer = self.range(3.5, 6.5),
        };
        rewindForFlight(&self.sharks[i]);
    }

    const school_specs = [_]struct { speed: f32, rest_dist: f32, color: Color }{
        .{ .speed = 28, .rest_dist = 24, .color = .{ .r = 0.49, .g = 0.83, .b = 0.99, .a = 0.34 } },
        .{ .speed = 34, .rest_dist = 14, .color = .{ .r = 0.22, .g = 0.74, .b = 0.97, .a = 0.40 } },
    };
    for (school_specs, 0..) |spec, si| {
        const go_right = self.rand() < 0.5;
        const ang = if (go_right) self.range(-0.18, 0.18) else std.math.pi + self.range(-0.18, 0.18);
        const band = swimBand(height, spec.rest_dist, 0.5, 0.5);
        var school = School{
            .cx = self.range(0.10, 0.90) * width,
            .cy = band.top + self.rand() * (band.bottom - band.top),
            .angle = ang,
            .speed = spec.speed,
            .rest_dist = spec.rest_dist,
            .color = spec.color,
        };
        for (&school.fish) |*f| {
            f.* = .{
                .ox = self.range(-56, 56),
                .oy = self.range(-24, 24),
                .size = if (si == 0) self.range(2.0, 3.2) else self.range(2.8, 4.2),
                .phase = self.range(0, std.math.tau),
                .x = school.cx,
                .y = school.cy,
            };
        }
        self.schools[si] = school;
    }

    self.seedKelp();

    for (&self.plankton) |*p| {
        p.* = .{
            .x = self.range(0, width),
            .y = self.range(0, height),
            .r = self.range(0.8, 2.2),
            .vy = self.range(8, 26),
            .drift = self.range(0, std.math.tau),
            .alpha = self.range(0.10, 0.38),
        };
    }
    for (&self.intro_particles) |*p| spawnIntroParticle(self, p, self.range(intro_particle_near, intro_particle_far));
}

pub fn seedKelp(self: *Ocean) void {
    const tints = [_]u32{ 0x083454, 0x0B4368, 0x0E527C, 0x093D60 };
    for (self.kelp[0..kelp_far_count], 0..) |*k, i| {
        const dist = 15.0 + self.range(0, 15);
        const lateral = self.range(0.42, 1.05) * dist;
        k.* = .{
            .side = if ((i & 1) == 0) -lateral else lateral,
            .dist = dist,
            .height = self.range(2.8, 5.2),
            .width = self.range(0.10, 0.16),
            .sway = self.range(0.22, 0.34),
            .phase = self.range(0, std.math.tau),
            .speed = self.range(0.55, 0.95),
            .alpha = self.range(0.30, 0.45),
            .tint_hex = tints[i % tints.len],
        };
    }
    const px_to_units = kelpRefUnitsPerPx();
    const half = kelp_edge_count / 2;
    for (self.kelp[kelp_far_count..], 0..) |*k, i| {
        const left = i < half;
        const local_i = if (left) i else i - half;
        const t = @as(f32, @floatFromInt(local_i)) / @as(f32, @floatFromInt(half));
        const edge_factor: f32 = if (left) 1.0 - t * 0.55 else 0.45 + t * 0.55;
        const ratio = (if (left) 0.015 + t * 0.21 else 0.77 + t * 0.21) + self.range(-0.01, 0.01);
        const front = i < 2 or i >= kelp_edge_count - 2;
        const dist = if (front) self.range(6.0, 7.0) else self.range(8.0, 11.0);
        const top_px = self.range(135, 290) * (0.65 + 0.45 * edge_factor);
        const units = dist * px_to_units;
        k.* = .{
            .side = (2.0 * ratio - 1.0) * dist,
            .dist = dist,
            .height = ocean_floor_depth + (top_px - 330.0) * units,
            .width = self.range(7, 13) * units,
            .sway = 23.0 * units,
            .phase = self.range(0, std.math.tau),
            .speed = self.range(0.65, 1.15),
            .alpha = self.range(0.20, 0.38),
            .tint_hex = tints[i % tints.len],
            .front = front,
        };
    }
    std.mem.sort(Kelp, &self.kelp, {}, kelpFartherFirst);

    const passby_tints = [_]u32{ 0x05223B, 0x072B47, 0x0A3552 };
    const span = intro_travel - 7.0;
    for (&self.passby_kelp, 0..) |*k, i| {
        const low = i % 5 == 4;
        const dist = -1.0 - (@as(f32, @floatFromInt(i)) + self.range(0.1, 0.9)) * span / passby_kelp_count;
        const lateral = if (low) self.range(0.1, 1.2) else self.range(1.3, 3.6);
        const left = ((i & 1) == 0) != (self.rand() < 0.2);
        k.* = .{
            .side = if (left) -lateral else lateral,
            .dist = dist,
            .height = if (low) self.range(0.8, 1.8) else self.range(3.0, 6.5),
            .width = if (low) self.range(0.05, 0.09) else self.range(0.07, 0.14),
            .sway = self.range(0.15, 0.30),
            .phase = self.range(0, std.math.tau),
            .speed = self.range(0.65, 1.15),
            .alpha = self.range(0.45, 0.70),
            .tint_hex = passby_tints[i % passby_tints.len],
        };
    }
}

pub fn deinit(self: *Ocean) void {
    self.water.deinit(self.a);
    freeSharkModel(&self.shark_model, self.a);
    freeSharkModel(&self.hammer_model, self.a);
    freeSharkModel(&self.tiger_model, self.a);
    freeSharkModel(&self.basking_model, self.a);
    freeSharkModel(&self.whale_model, self.a);
    for (&self.silhouettes) |*si| si.deinit(self.a);
}

pub fn takeLauncherSharks(self: *Ocean, where: *const fn ([*]shark_outline.Snapshot, u32) callconv(.c) u32) void {
    if (!(self.width > 0 and self.height > 0)) return;
    var snap: [shark_count]shark_outline.Snapshot = undefined;
    const n = @min(where(&snap, shark_count), shark_count);
    for (snap[0..n], self.sharks[0..n]) |*o, *s| {
        if (o.active == 0 or o.kind > @intFromEnum(ModelKind.whale)) continue;
        if (!(std.math.isFinite(o.x) and std.math.isFinite(o.y) and std.math.isFinite(o.yaw) and
            std.math.isFinite(o.pitch) and o.size > 0 and o.size < 4 and o.speed >= 0 and o.speed < 1000)) continue;
        const kind: ModelKind = @enumFromInt(o.kind);
        const giant = isGiant(kind);
        s.model_kind = kind;
        s.size = o.size;
        s.speed = o.speed;
        s.base_speed = o.speed / 160.0;
        s.x = o.x * self.width;
        s.y = o.y * self.height;
        s.yaw = o.yaw;
        s.pitch = o.pitch;
        s.yaw_rate = 0;
        s.pitch_rate = 0;
        s.bank = 0;
        s.turn_avg = 0;
        s.life = .active;
        s.offscreen_timer = 0;
        s.style = .cruise;
        s.arc_active = false;
        const dir_x = -@sin(o.yaw) * @cos(o.pitch);
        const dir_y = -@sin(o.pitch);
        const pad: f32 = if (giant) 440.0 else 280.0;
        s.target_x = if (dir_x >= 0) self.width + pad else -pad;
        const ahead = if (@abs(dir_x) > 0.05) (s.target_x - s.x) / dir_x else 0;
        const band = sharkBand(self.height, s.lane_z, s.size);
        s.target_y = std.math.clamp(s.y + dir_y * ahead, band.top, band.bottom);
        s.target_timer = @max(s.target_timer, 3.5);
    }
}

pub fn resize(self: *Ocean, width: f32, height: f32) void {
    if (width <= 0 or height <= 0) return;
    if (width == self.width and height == self.height) return;
    if (!(self.width > 0 and self.height > 0)) {
        self.width = width;
        self.height = height;
        return;
    }
    const m = ViewRemap{
        .k = height / self.height,
        .from_x = self.width * 0.5,
        .from_y = self.height * 0.5,
        .to_x = width * 0.5,
        .to_y = height * 0.5,
    };
    for (&self.sharks) |*s| {
        s.x = m.x(s.x);
        s.y = m.y(s.y);
        s.target_x = m.x(s.target_x);
        s.target_y = m.y(s.target_y);
        s.follow_x = m.x(s.follow_x);
        s.follow_y = m.y(s.follow_y);
    }
    for (&self.schools) |*school| {
        school.cx = m.x(school.cx);
        school.cy = m.y(school.cy);
        for (&school.fish) |*f| {
            f.x = m.x(f.x);
            f.y = m.y(f.y);
        }
    }
    for (&self.plankton) |*p| {
        p.x = m.x(p.x);
        p.y = m.y(p.y);
    }
    self.width = width;
    self.height = height;
}
