//! Living underwater aquarium scene painted natively through the engine's
//! frame recorder (2D SDF quads + hardware Direct3D 11 27-bone skinned sharks).
//!
//! All simulation state lives in fixed-size arrays, so a frame never allocates.
//! All shark species blend their full 27-bone biomechanical animation clips
//! (Swim, SwimFast, TurnLeft, TurnRight, IdleFloat) in real time at an elevated
//! 3/4 hero angle matching preview_34.
const std = @import("std");
const motor = @import("motor");
const gpu = motor.renderer;
const model3d = motor.model3d;
const shark_outline = motor.shark_outline;

comptime {
    // The launcher's sharks name their kind by this enum's order.
    for (@typeInfo(ModelKind).@"enum".fields, @typeInfo(shark_outline.Kind).@"enum".fields) |a, b| {
        if (!std.mem.eql(u8, a.name, b.name) or a.value != b.value) @compileError("ModelKind and shark_outline.Kind differ");
    }
}

/// The shark GLBs of `models/`, packed by the build (only the clips in `models/clips.txt`,
/// deflated). A plain build embeds them; a launcher build reads them from the app's .pak file
/// (src/launcher/pak_models.zig). `models.find` gives null for a model that isn't there.
const models = @import("models");

pub const shark_count = 9;
pub const fish_school_count = 2;
pub const fish_per_school = 12;
/// Kelp that stands in view at rest: a faint far forest and the stalks along the screen edges.
const kelp_far_count = 10;
const kelp_edge_count = 14;
pub const kelp_count = kelp_far_count + kelp_edge_count;
/// Kelp along the flight path, behind the resting camera: it is passed during the opening flight.
pub const passby_kelp_count = 30;
pub const plankton_count = 52;
pub const wave_w: usize = 192;
pub const wave_h: usize = 120;
const wave_cells: usize = wave_w * wave_h;
const wave_step_dt: f32 = 1.0 / 60.0;

pub const Color = gpu.Color;

const half_pi: f32 = std.math.pi * 0.5;
const cam_fov_y: f32 = 0.60;
const cam_z: f32 = 16.0;
/// Elevated 3/4 camera pitch (~24 deg from above) matching `preview_34.png`:
/// reveals the glossy sky-cyan crown, wide sweeping pectoral wings, cute eyes
/// and the hammerhead's T-shaped head from every swimming heading.
const hero_elev_rad: f32 = 0.42;

/// Simulation time a shark drifts off-screen before entering `dormant`.
const offscreen_grace_seconds: f32 = 1.5;

/// Time for a shark to ease between roaming and pointer-following steering.
const follow_blend_seconds: f32 = 0.9;
/// Idle time after which a pointer-following shark starts to tire: its orbit and tail slow down.
const follow_tired_after_seconds: f32 = 4.0;
/// Idle time after which a pointer-following shark gives up and swims off to roam.
const follow_leave_after_seconds: f32 = 8.0;
/// Projected half-size of the hero shark as a fraction of the window height. Projection scales
/// with the height; measured 0.17 (width) and 0.14 (height) at 1000x640 and 1600x1000, plus slack.
const follow_body_half_x: f32 = 0.18;
const follow_body_half_y: f32 = 0.15;
// Pointer chase. The chaser circles the pointer as sharks circle: a level, lazy loop around it,
// wide across the screen and shallow in depth, so it swims past the pointer and turns round in
// front of it and behind it while keeping its distance from the viewer: its size barely changes,
// wherever the pointer goes. Lengths are shares of the window height, as the projection is.
/// Radius of that loop across the screen.
const chase_orbit_share: f32 = 0.2;
/// Depth of the loop, in front of the pointer and behind it, as a share of its radius across.
const chase_depth_share: f32 = 0.4;
/// Along an edge the loop narrows across the screen to this share of its radius and keeps its depth.
const chase_orbit_min_share: f32 = 0.4;
/// The loop's centre follows the pointer with this lag, so a shaky hand does not shake the shark.
const chase_center_seconds: f32 = 0.15;
/// Swimming speed on the loop and fastest speed toward it, in px/s at the chaser's depth.
const chase_orbit_speed: f32 = 125.0;
const chase_max_speed: f32 = 460.0;
/// Depth the pointer-follow shark may stray in front of and behind its lane, in scene units, a
/// little more than its loop needs: its size changes by about 5% at most.
const chase_depth_max: f32 = 0.7;
/// Depth a roaming shark may stray in front of and behind its lane, in scene units.
const roam_depth_max: f32 = 1.35;
/// Depth a shark covers per pixel of swim, in scene units per `px_per_unit` pixels. Sharks turn
/// toward the viewer and away freely but close in on it at about this share of their speed,
/// so their size changes gently.
const depth_speed_share: f32 = 0.32;
/// Fastest turn while chasing, in rad/s: a U-turn takes about a second and a half.
const chase_max_yaw_rate: f32 = 2.4;
/// Steepest climb or dive while chasing, for a moment in a swoop.
const chase_max_pitch: f32 = 1.0;
// The chaser swims for the pointer's height as a fish darts for food: it speeds up, swoops at
// up to `chase_climb_speed`, and eases out over the last `chase_climb_ease` px to arrive
// level instead of creeping in.
/// Fastest climb or dive, in px/s.
const chase_climb_speed: f32 = 400.0;
/// Height over which the climb eases out, in px.
const chase_climb_ease: f32 = 100.0;
/// Slope it swims at for a fast climb: it speeds up rather than climb steeper.
const chase_climb_pitch: f32 = 0.85;
/// Roll into its fastest turn while chasing, in radians (roaming sharks roll 0.12).
const chase_lean: f32 = 0.28;
/// Share of giant crossings that keep below the input; the rest may pass behind it.
const giant_clear_share: f32 = 0.8;
/// Half the height of a giant's body, in scene units per unit of shark size.
const giant_half_body: f32 = 0.7;
/// Steepest pitch of a giant finding its way back to its rows, in radians.
const giant_return_pitch: f32 = 0.30;

/// Unified off-screen margins shared by culling and exit detection so a shark
/// never pops out while still inside the visible frustum padding.
const whale_margin_x: f32 = 420.0;
const whale_margin_y: f32 = 310.0;
const shark_margin_x: f32 = 220.0;
const shark_margin_y: f32 = 185.0;

// Opening flight. While the GPU backend loads, the camera waits `intro_travel` units behind its
// resting point. Then it flies forward and stops there. Everything in the water is placed in 3D,
// so the kelp it passes streams by and the sharks and the input come out of the haze and grow
// with true perspective.
const intro_seconds: f32 = 3.6;
/// The flight speeds up for the first 18 % of its time and brakes over the last 45 %.
const intro_ease = Ease{ .accel = 0.18, .brake = 0.45 };
/// Distance flown, in scene units (read as metres). The top speed is about 44 km/h.
const intro_travel: f32 = 30.0;
/// The first GPU frames start from the still water of the CPU frames and fade into the live
/// water, with its veils and marine snow, over this many seconds.
const intro_still_seconds: f32 = 0.7;
const intro_particle_count = 96;
const intro_particle_near: f32 = 0.8;
const intro_particle_far: f32 = 34.0;
/// Shutter time of the marine-snow streaks, about 1/40 s.
const intro_particle_exposure: f32 = 0.024;
/// Underwater visibility: each `water_visibility` units of extra water keeps 1/e of the contrast.
const water_visibility: f32 = 11.0;
/// The input rests this far in front of the camera and arrives with it.
const composer_rest_dist: f32 = 5.0;
// Camera pan between the input and the workspace. Both rest `composer_rest_dist` in front of the
// camera, one view width apart. The camera swipes sideways between them with the speed profile of
// its flight in, and everything in the water slides by at its own depth.
const pan_seconds: f32 = 1.55;
/// The pan speeds up over its first quarter and slows down over its last 60 %: it rushes while
/// the whale shark fills the screen and still drifts in, slowly, as its tail goes by.
const pan_ease = Ease{ .accel = 0.25, .brake = 0.60 };
/// The whale shark's pass after Enter, in seconds.
const whale_pass_seconds: f32 = 4.2;
/// After Enter the camera sets off half way through the whale shark's pass, once its body fills
/// the screen.
pub const pan_after_whale_seconds: f32 = 0.5 * whale_pass_seconds;
/// Shutter time of the swipe's motion blur, about 1/30 s.
const pan_swipe_exposure: f32 = 0.034;
/// Distance of the plankton layers from the camera: the front layer drifts close by.
const plankton_front_dist: f32 = 3.5;
const plankton_back_dist: f32 = 7.0;
/// Seafloor depth below the camera. The water shader (`oceanFloorDepth`) uses the same value.
const ocean_floor_depth: f32 = 4.0;
/// Water surface height above the camera, as `oceanSurfaceHeight` in the water shader.
const ocean_surface_height: f32 = 2.4;

/// A range of screen rows, top to bottom, in pixels of the resting view.
pub const Rows = struct { top: f32, bottom: f32 };

/// Screen rows, at rest, between which a swimmer `dist` units ahead keeps its centre so it
/// stays `below_surface` units under the water surface and `above_floor` units over the
/// seafloor. Far away the band closes in on the horizon, as it does in real water.
fn swimBand(height: f32, dist: f32, below_surface: f32, above_floor: f32) Rows {
    const unit_px = height * 0.5 / @tan(cam_fov_y * 0.5) / @max(dist, 1.0);
    const top = height * 0.5 - (ocean_surface_height - below_surface) * unit_px;
    const bottom = height * 0.5 + (ocean_floor_depth - above_floor) * unit_px;
    return .{ .top = top, .bottom = @max(bottom, top) };
}

/// The swim band of a fish school's centre.
fn schoolBand(school: *const School, height: f32) Rows {
    return swimBand(height, school.rest_dist, 0.5, 0.5);
}

/// The swim band of a shark in its depth lane. Bigger sharks keep more water over their backs.
fn sharkBand(height: f32, lane_z: f32, size: f32) Rows {
    return swimBand(height, cam_z - lane_z, 0.75 + 0.5 * size, 0.45 + 0.35 * size);
}

/// Giants are the whale shark and the basking shark, which is sized to match it: they share
/// its slow, wide motion and its large margins off screen.
fn isGiant(kind: ModelKind) bool {
    return kind == .whale or kind == .basking;
}

/// Turn rate in rad/s while banking a U-turn. Giants turn wide and slow.
fn arcRateOf(kind: ModelKind) f32 {
    return if (isGiant(kind)) 0.44 else 1.08;
}

/// Basking mouth: closed off screen, open to this angle while visible. The jaw opens along
/// negative X, as in the FeedSwim clip (about -50 degrees, bind pose -3.3 degrees).
const basking_mouth_open_rad: f32 = 0.82;
const basking_mouth_open_seconds: f32 = 1.2;
const basking_mouth_close_seconds: f32 = 0.5;

/// Opens or closes the basking mouth. It opens slowly while visible and closes quickly once off
/// screen, so it never arrives open.
fn stepMouth(s: *Shark, width: f32, height: f32, dt: f32) void {
    if (s.model_kind != .basking) return;
    const visible = s.life == .active and s.x > 0 and s.x < width and s.y > 0 and s.y < height;
    const goal: f32 = if (visible) basking_mouth_open_rad else 0;
    const seconds = if (visible) basking_mouth_open_seconds else basking_mouth_close_seconds;
    s.mouth = moveToward(s.mouth, goal, dt * basking_mouth_open_rad / seconds);
}

fn sharkMargins(is_giant: bool) struct { x: f32, y: f32 } {
    return if (is_giant)
        .{ .x = whale_margin_x, .y = whale_margin_y }
    else
        .{ .x = shark_margin_x, .y = shark_margin_y };
}

const Point = struct { x: f32, y: f32 };

/// How far the chaser's centre keeps from the window edges. Across, its head may reach the
/// edge, as a turning body is seen shortened; down, the whole body stays in.
fn chaseInset(height: f32) Point {
    return .{ .x = 0.7 * follow_body_half_x * height, .y = follow_body_half_y * height };
}

/// Where the chaser aims: the pointer, kept `chaseInset` from the edges.
fn chaseAim(px: f32, py: f32, width: f32, height: f32) Point {
    const inset = chaseInset(height);
    return .{ .x = insideBand(px, inset.x, width), .y = insideBand(py, inset.y, height) };
}

/// Vertical speed, in px/s (down positive), at which a chaser `dy` px above the pointer's height
/// swims for it: full speed from afar, slowing smoothly as it comes level, and only drifting
/// for the last few pixels, so a small offset does not tip its nose.
fn chaseClimbSpeed(dy: f32) f32 {
    const u = @abs(dy) / chase_climb_ease;
    return std.math.sign(dy) * chase_climb_speed * (1.0 - @exp(-u * @sqrt(u)));
}

/// Pixels per scene unit at the depth of a lane, in a view `height` px tall.
fn laneUnitPx(height: f32, lane_z: f32) f32 {
    return height * 0.5 / @tan(cam_fov_y * 0.5) / @max(cam_z - lane_z, 1.0);
}

/// Clamps `v` into [inset, size - inset]. A window too small for the band collapses to its middle.
fn insideBand(v: f32, inset: f32, size: f32) f32 {
    if (size < 2.0 * inset) return size * 0.5;
    return std.math.clamp(v, inset, size - inset);
}

pub fn rgba(hex_value: u32) Color {
    return .{
        .r = @as(f32, @floatFromInt((hex_value >> 16) & 0xFF)) / 255,
        .g = @as(f32, @floatFromInt((hex_value >> 8) & 0xFF)) / 255,
        .b = @as(f32, @floatFromInt(hex_value & 0xFF)) / 255,
        .a = 1,
    };
}

pub fn rgbaA(hex_value: u32, alpha: f32) Color {
    var c = rgba(hex_value);
    c.a = alpha;
    return c;
}

fn premul(c: Color) Color {
    return .{ .r = c.r * c.a, .g = c.g * c.a, .b = c.b * c.a, .a = c.a };
}

// ---------------------------------------------------------------------------
// Shark models (27-bone animated rigs)
// ---------------------------------------------------------------------------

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
    /// Posed mouth of the basking shark; null for models without a hinged jaw.
    jaw: ?JawRig = null,
};

/// The basking shark's jaw is posed in code: its clips keep the jaw closed, so the gape is a
/// rotation about the jaw's own hinge, carried by the posed head.
pub const JawRig = struct {
    /// Skin palette slot of the jaw joint.
    skin: usize,
    /// Node of the jaw's parent, whose posed global carries the jaw.
    head_node: u32,
    /// Closed jaw rest transform, read before any clip is sampled.
    rest: model3d.Mat4,
    inv_bind: model3d.Mat4,
};

fn jawRigOf(m: *const model3d.Model3D) ?JawRig {
    const jaw = m.spine_bones.jaw orelse return null;
    const head = m.spine_bones.head orelse return null;
    // Only a childless jaw hanging directly off the head can be posed in code.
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

/// Loads the packed model called `name` (its file name in `models/` without `.glb`).
fn loadSharkModelNamed(a: std.mem.Allocator, name: []const u8, out: *SharkModel) void {
    const packed_model = models.find(name) orelse {
        out.loaded = false;
        return;
    };
    const t0 = motor.win32.clockNow();
    loadSharkModelPacked(a, packed_model, out);
    motor.devtrace.mark("modelo {s} cargado en {d} ms ({d} KB).", .{ name, motor.devtrace.msSince(t0), packed_model.size / 1024 });
}

const ModelJob = struct { name: []const u8, out: *SharkModel };

/// Loads every model at once, one thread each (inflating and parsing are independent; GDI+ takes
/// its own lock for the textures), and waits for all of them. A thread that can't start loads its
/// model here instead.
fn loadSharkModels(a: std.mem.Allocator, jobs: []const ModelJob) void {
    var threads: [8]?std.Thread = [_]?std.Thread{null} ** 8;
    for (jobs, 0..) |job, i| {
        threads[i] = std.Thread.spawn(.{}, loadSharkModelNamed, .{ a, job.name, job.out }) catch null;
    }
    for (jobs, 0..) |job, i| {
        if (threads[i]) |t| t.join() else loadSharkModelNamed(a, job.name, job.out);
    }
}

/// Inflates a packed model, loads it and frees the inflated bytes: the model keeps its own copies.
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

// ---------------------------------------------------------------------------
// Simulation
// ---------------------------------------------------------------------------

pub const Species = enum {
    whale_shark,
    abyss_deep,
    far_deep,
    far_mid,
    mid_deep,
    mid_ocean,
    near_mid,
    near_front,
    curious,
};
pub const ModelKind = enum { cute, hammerhead, tiger, basking, whale };
pub const SharkLife = enum { active, grace, dormant };
pub const SwimStyle = enum {
    cruise,
    arc_turn,
    weave,
    burst_glide,
};

pub const Shark = struct {
    species: Species,
    model_kind: ModelKind = .cute,
    style: SwimStyle = .cruise,
    style_timer: f32 = 4.0,
    style_phase: f32 = 0,
    turn_dir: f32 = 1.0,
    cruise_speed_mul: f32 = 1.0,
    arc_active: bool = false,
    life: SharkLife = .active,
    /// Countdown for the current off-screen phase: `offscreen_grace_seconds`
    /// while in `grace`, or staggered respawn delay while in `dormant`.
    offscreen_timer: f32 = 0,
    x: f32 = 0,
    y: f32 = 0,
    lane_z: f32 = 0,
    dz: f32 = 0,
    depth_z: f32 = 0,
    yaw: f32 = -half_pi - 0.44,
    yaw_rate: f32 = 0,
    pitch: f32 = 0,
    pitch_rate: f32 = 0,
    speed: f32 = 0,
    base_speed: f32 = 0,
    size: f32 = 1,
    fog_amount: f32 = 0.1,
    depth_alpha: f32 = 1,
    follows_mouse: bool = false,
    excitement: f32 = 0,
    wag_phase: f32 = 0,
    /// Continuous tail-beat counter (in full stroke cycles) shared across all
    /// clips so Swim/Fast/Turn/Idle stay 100% phase-locked with zero loop jumps.
    stroke_phase: f32 = 0,
    turn_blend: f32 = 0, // -1 = TurnRight, +1 = TurnLeft
    spine_bend: f32 = 0, // real-time procedural horizontal C-curve flex
    spine_pitch: f32 = 0, // real-time procedural vertical climb/dive arch
    fast_blend: f32 = 0, // 0 = Swim, 1 = SwimFast
    idle_blend: f32 = 0, // 0 = active, 1 = IdleFloat
    mouth: f32 = 0, // basking jaw opening in radians, 0 = closed
    /// Way the chaser circles the pointer, seen from above: 1 anticlockwise, -1 clockwise.
    orbit_dir: f32 = 1,
    /// Centre of that circle on the screen, trailing the pointer.
    chase_cx: f32 = 0,
    chase_cy: f32 = 0,
    /// Set while the chaser is on the pointer; a new chase starts its circle at the pointer.
    chase_engaged: bool = false,
    bank: f32 = 0,
    target_x: f32 = 0,
    target_y: f32 = 0,
    target_dz: f32 = 0,
    target_timer: f32 = 0,
    /// Pointer-following weight: 0 = roaming, 1 = chasing the pointer.
    follow_mix: f32 = 0,
    /// Set once a chase has ended: the shark heads straight out of the window and makes no roaming decisions until it leaves.
    leaving: bool = false,
    /// Pointer-chase steering target. `target_*` stays the roaming target.
    follow_x: f32 = 0,
    follow_y: f32 = 0,
    follow_dz: f32 = 0,
    /// Long-run average of the turn. The body leans by the difference, so a
    /// sustained turn does not park the tail on one side.
    turn_avg: f32 = 0,
    /// A giant on this crossing keeps below the input, where it is seen whole.
    clear_of_input: bool = false,
};

pub const Fish = struct {
    ox: f32 = 0,
    oy: f32 = 0,
    size: f32 = 1,
    phase: f32 = 0,
    x: f32 = 0,
    y: f32 = 0,
    vx: f32 = 0,
    vy: f32 = 0,
};

pub const School = struct {
    cx: f32 = 0,
    cy: f32 = 0,
    angle: f32 = 0,
    speed: f32 = 1,
    /// Distance from the resting camera, in scene units.
    rest_dist: f32 = 14,
    color: Color = .{ .r = 1, .g = 1, .b = 1, .a = 0.4 },
    fish: [fish_per_school]Fish = undefined,
};

/// A kelp stalk standing on the seafloor. Lengths are scene units.
pub const Kelp = struct {
    /// Lateral place: the root is `side / distance` half view-widths from the centre of the view,
    /// so the edge stalks hug the window edges whatever its shape.
    side: f32 = 0,
    /// Distance in front of the resting camera. Negative for stalks behind it, which the
    /// camera passes during the opening flight.
    dist: f32 = 8,
    height: f32 = 3,
    width: f32 = 0.08,
    /// Sideways reach of the tip as the current sways it.
    sway: f32 = 0.18,
    phase: f32 = 0,
    speed: f32 = 1,
    alpha: f32 = 0.3,
    tint_hex: u32 = 0x0C486E,
    /// Drawn after the sharks: the stalks nearest the camera.
    front: bool = false,
};

pub const Plankton = struct {
    x: f32 = 0,
    y: f32 = 0,
    r: f32 = 1,
    vy: f32 = 0,
    drift: f32 = 0,
    alpha: f32 = 0,
};

/// Real-time 2D isotropic shallow-water wave heightfield (192x120) that packs
/// surface slopes + height into a GPU-sampled BGRA8 normal map with zero
/// per-frame allocations and zero CPU/GPU cost while the water is calm.
pub const WaterSim = struct {
    cur: []f32 = &.{},
    prev: []f32 = &.{},
    bgra: []u8 = &.{},
    img: gpu.Image = .{},
    sim_acc: f32 = 0,
    active: bool = false,

    pub fn init(self: *WaterSim, a: std.mem.Allocator) !void {
        const cur = try a.alloc(f32, wave_cells);
        errdefer a.free(cur);
        const prev = try a.alloc(f32, wave_cells);
        errdefer a.free(prev);
        const bgra = try a.alloc(u8, wave_cells * 4);
        errdefer a.free(bgra);
        @memset(cur, 0);
        @memset(prev, 0);
        fillFlatNormalMap(bgra);
        self.* = .{
            .cur = cur,
            .prev = prev,
            .bgra = bgra,
            .img = .{
                .id = 1,
                .w = @intCast(wave_w),
                .h = @intCast(wave_h),
                .bgra = bgra,
            },
            .sim_acc = 0,
            .active = false,
        };
    }

    pub fn deinit(self: *WaterSim, a: std.mem.Allocator) void {
        if (self.cur.len > 0) a.free(self.cur);
        if (self.prev.len > 0) a.free(self.prev);
        if (self.bgra.len > 0) a.free(self.bgra);
        self.* = .{};
    }

    fn fillFlatNormalMap(bgra: []u8) void {
        var i: usize = 0;
        while (i < bgra.len) : (i += 4) {
            bgra[i + 0] = 128; // B = height (0)
            bgra[i + 1] = 128; // G = ny (0)
            bgra[i + 2] = 128; // R = nx (0)
            bgra[i + 3] = 255;
        }
    }

    pub fn injectDrop(self: *WaterSim, u: f32, v: f32, radius_cells: f32, strength: f32) void {
        if (self.cur.len == 0) return;
        const cx = std.math.clamp(u, 0.0, 1.0) * @as(f32, @floatFromInt(wave_w - 1));
        const cy = std.math.clamp(v, 0.0, 1.0) * @as(f32, @floatFromInt(wave_h - 1));
        self.stampBrush(cx, cy, radius_cells, strength, strength * 0.30);
        self.active = true;
    }

    pub fn injectStroke(self: *WaterSim, nu0: f32, nv0: f32, nu1: f32, nv1: f32, radius_cells: f32, strength: f32) void {
        if (self.cur.len == 0) return;
        const x0 = std.math.clamp(nu0, 0.0, 1.0) * @as(f32, @floatFromInt(wave_w - 1));
        const y0 = std.math.clamp(nv0, 0.0, 1.0) * @as(f32, @floatFromInt(wave_h - 1));
        const x1 = std.math.clamp(nu1, 0.0, 1.0) * @as(f32, @floatFromInt(wave_w - 1));
        const y1 = std.math.clamp(nv1, 0.0, 1.0) * @as(f32, @floatFromInt(wave_h - 1));
        const dx = x1 - x0;
        const dy = y1 - y0;
        const dist = @sqrt(dx * dx + dy * dy);
        const steps: usize = @min(@as(usize, 40), @max(@as(usize, 1), @as(usize, @intFromFloat(@ceil(dist * 1.8)))));
        const inv_steps = 1.0 / @as(f32, @floatFromInt(steps));
        // Distribute impulse evenly along the stroke so fast sweeps stay 100% uniform.
        const step_amp = strength * inv_steps;
        var s: usize = 1;
        while (s <= steps) : (s += 1) {
            const frac = @as(f32, @floatFromInt(s)) * inv_steps;
            self.stampBrush(x0 + dx * frac, y0 + dy * frac, radius_cells, step_amp, step_amp * 0.40);
        }
        self.active = true;
    }

    fn stampBrush(self: *WaterSim, cx: f32, cy: f32, radius: f32, cur_amp: f32, prev_amp: f32) void {
        const r_i: i32 = @intFromFloat(@ceil(radius));
        const ix_center: i32 = @intFromFloat(@round(cx));
        const iy_center: i32 = @intFromFloat(@round(cy));
        const min_x = @max(@as(i32, 2), ix_center - r_i);
        const max_x = @min(@as(i32, @intCast(wave_w - 3)), ix_center + r_i);
        const min_y = @max(@as(i32, 2), iy_center - r_i);
        const max_y = @min(@as(i32, @intCast(wave_h - 3)), iy_center + r_i);
        const inv_r = 1.0 / @max(radius, 0.5);

        var iy = min_y;
        while (iy <= max_y) : (iy += 1) {
            const dy = @as(f32, @floatFromInt(iy)) - cy;
            const row = @as(usize, @intCast(iy)) * wave_w;
            var ix = min_x;
            while (ix <= max_x) : (ix += 1) {
                const dx = @as(f32, @floatFromInt(ix)) - cx;
                const d_norm = @sqrt(dx * dx + dy * dy) * inv_r;
                if (d_norm >= 1.0) continue;
                // C1-smooth raised-cosine kernel prevents grid ringing.
                const w_k = 0.5 * (1.0 + @cos(std.math.pi * d_norm));
                const idx = row + @as(usize, @intCast(ix));
                self.cur[idx] = std.math.clamp(self.cur[idx] + cur_amp * w_k, -1.15, 1.15);
                self.prev[idx] = std.math.clamp(self.prev[idx] + prev_amp * w_k, -1.15, 1.15);
            }
        }
    }

    pub fn update(self: *WaterSim, dt: f32) void {
        if (!self.active or self.cur.len == 0) return;
        self.sim_acc = @min(self.sim_acc + dt, wave_step_dt * 2.5);
        var stepped = false;
        while (self.sim_acc >= wave_step_dt) {
            self.sim_acc -= wave_step_dt;
            self.stepOnce();
            stepped = true;
        }
        if (!stepped) return;
        self.packNormals();
    }

    fn stepOnce(self: *WaterSim) void {
        const cur = self.cur;
        const prev = self.prev;
        const w = wave_w;
        const h = wave_h;
        var max_e: f32 = 0;

        var y: usize = 1;
        while (y < h - 1) : (y += 1) {
            const row = y * w;
            const ey = @min(y, h - 1 - y);
            var x: usize = 1;
            while (x < w - 1) : (x += 1) {
                const idx = row + x;
                const avg_card = cur[idx - 1] + cur[idx + 1] + cur[idx - w] + cur[idx + w];
                const avg_diag = cur[idx - w - 1] + cur[idx - w + 1] + cur[idx + w - 1] + cur[idx + w + 1];
                const lap = 0.20 * avg_card + 0.05 * avg_diag - cur[idx];
                const edge_dist = @min(ey, @min(x, w - 1 - x));
                const damp: f32 = if (edge_dist < 6)
                    0.885 + 0.009 * @as(f32, @floatFromInt(edge_dist))
                else
                    0.942;
                const next = std.math.clamp((2.0 * cur[idx] - prev[idx] + 0.34 * lap) * damp, -0.85, 0.85);
                prev[idx] = next;
                const a_next = @abs(next);
                if (a_next > max_e) max_e = a_next;
            }
        }

        // Swap ping-pong height buffers.
        self.cur = prev;
        self.prev = cur;

        if (max_e < 0.0005) {
            @memset(self.cur, 0);
            @memset(self.prev, 0);
            fillFlatNormalMap(self.bgra);
            self.img.id += 1;
            self.active = false;
            self.sim_acc = 0;
        }
    }

    fn packNormals(self: *WaterSim) void {
        if (!self.active) return;
        const cur = self.cur;
        const bgra = self.bgra;
        const w = wave_w;
        const h = wave_h;

        var y: usize = 1;
        while (y < h - 1) : (y += 1) {
            const row = y * w;
            var x: usize = 1;
            while (x < w - 1) : (x += 1) {
                const idx = row + x;
                // 3x3 Sobel gradient produces silky, alias-free water normals.
                const tl = cur[idx - w - 1];
                const tc = cur[idx - w];
                const tr = cur[idx - w + 1];
                const ml = cur[idx - 1];
                const mr = cur[idx + 1];
                const bl = cur[idx + w - 1];
                const bc = cur[idx + w];
                const br = cur[idx + w + 1];
                const gx = (tr + 2.0 * mr + br) - (tl + 2.0 * ml + bl);
                const gy = (bl + 2.0 * bc + br) - (tl + 2.0 * tc + tr);
                const nx = std.math.clamp(gx * 0.62, -1.0, 1.0);
                const ny = std.math.clamp(gy * 0.62, -1.0, 1.0);
                const hv = std.math.clamp(cur[idx] * 1.25, -1.0, 1.0);
                const o = idx * 4;
                bgra[o + 0] = @intFromFloat(std.math.clamp(128.0 + hv * 127.0, 0.0, 255.0));
                bgra[o + 1] = @intFromFloat(std.math.clamp(128.0 + ny * 127.0, 0.0, 255.0));
                bgra[o + 2] = @intFromFloat(std.math.clamp(128.0 + nx * 127.0, 0.0, 255.0));
                bgra[o + 3] = 255;
            }
        }
        self.img.id += 1;
    }
};

pub const Mote = struct {
    x: f32 = 0,
    y: f32 = 0,
    vx: f32 = 0,
    vy: f32 = 0,
    r: f32 = 1.5,
    age: f32 = 0,
    max_age: f32 = 0.8,
};

pub const transition_mote_capacity = 72;

pub const TransitionState = struct {
    active: bool = false,
    elapsed: f32 = 0,
    duration: f32 = 2.85,
    last_ns: i64 = 0,
    just_finished: bool = false,
    stroke_phase: f32 = 0,
    motes: [transition_mote_capacity]Mote = undefined,
    mote_count: usize = 0,
    mote_acc: f32 = 0,
    wave_acc: f32 = 0,
};

/// Sideways camera move between the input (0) and the workspace (1).
pub const Pan = struct {
    /// Where the camera is, as a share of the view width at the input's distance.
    at: f32 = 0,
    from: f32 = 0,
    to: f32 = 0,
    /// Seconds into the move; negative while it waits to start.
    elapsed: f32 = 0,
    moving: bool = false,
};

/// Scene units between the input and the workspace: one view width at the input's distance.
fn panSpan(width: f32, height: f32) f32 {
    return 2.0 * composer_rest_dist * @tan(cam_fov_y * 0.5) * width / @max(height, 1.0);
}

pub const IntroPhase = enum { loading, launch, settled };

pub const Intro = struct {
    phase: IntroPhase = .loading,
    /// Seconds since the launch began.
    elapsed: f32 = 0,
    /// Set once when the flight begins and the UI may appear far away; taken by `takeReveal`.
    reveal_pending: bool = false,
};

const IntroParticle = struct {
    /// Scene position in units. Particles drift slowly and fly toward the camera during the rush.
    x: f32 = 0,
    y: f32 = 0,
    /// Distance ahead of the camera in units.
    d: f32 = 1,
    /// Radius in units.
    r: f32 = 0.03,
    /// Peak opacity.
    alpha: f32 = 0.5,
    /// Drift in units per second, so the snow keeps moving after the camera stops.
    drift_x: f32 = 0,
    drift_y: f32 = 0,
};

/// Moves a point of the resting view to where the same spot of water is drawn after a resize:
/// about the middle of the view, scaled by `k`, the ratio of the new height to the old.
const ViewRemap = struct {
    k: f32,
    from_x: f32,
    from_y: f32,
    to_x: f32,
    to_y: f32,

    fn x(m: ViewRemap, v: f32) f32 {
        return m.to_x + (v - m.from_x) * m.k;
    }

    fn y(m: ViewRemap, v: f32) f32 {
        return m.to_y + (v - m.from_y) * m.k;
    }
};

pub const Ocean = struct {
    a: std.mem.Allocator = undefined,
    width: f32 = 1000,
    height: f32 = 640,
    time: f32 = 0,
    last_ns: i64 = 0,
    rng: u32 = 0x1234_5678,
    sharks: [shark_count]Shark = undefined,
    shark_model: SharkModel = .{},
    hammer_model: SharkModel = .{},
    tiger_model: SharkModel = .{},
    basking_model: SharkModel = .{},
    whale_model: SharkModel = .{},
    schools: [fish_school_count]School = undefined,
    /// Sorted far to near, so each layer paints in order.
    kelp: [kelp_count]Kelp = [_]Kelp{.{}} ** kelp_count,
    passby_kelp: [passby_kelp_count]Kelp = [_]Kelp{.{ .dist = -1 }} ** passby_kelp_count,
    plankton: [plankton_count]Plankton = undefined,
    water: WaterSim = .{},
    transition: TransitionState = .{},
    pan: Pan = .{},
    mouse_x: f32 = 0,
    mouse_y: f32 = 0,
    mouse_active: bool = false,
    last_mouse_ns: i64 = 0,

    mouse_in_composer: bool = false,
    /// Rows the input covers in the resting view, when it is shown. Most giants keep below it;
    /// one in front of it when it appears dives gently out of the way.
    input_rows: ?Rows = null,
    intro: Intro = .{},
    /// Set once the sharks of the launcher's first frame have been taken over (or there were none).
    took_launcher_sharks: bool = false,
    intro_particles: [intro_particle_count]IntroParticle = [_]IntroParticle{.{}} ** intro_particle_count,
    /// Each slot's far silhouette while the intro shows them (`paintSharkSilhouette`).
    silhouettes: [shark_count]SilhouetteImage = [_]SilhouetteImage{.{}} ** shark_count,

    fn rand(self: *Ocean) f32 {
        self.rng ^= self.rng << 13;
        self.rng ^= self.rng >> 17;
        self.rng ^= self.rng << 5;
        return @as(f32, @floatFromInt(self.rng & 0xFFFFFF)) / @as(f32, @floatFromInt(0xFFFFFF));
    }

    fn range(self: *Ocean, lo: f32, hi: f32) f32 {
        return lo + (hi - lo) * self.rand();
    }

    fn seedRng(self: *Ocean) void {
        // Mix wall clock, monotonic perf counter, and struct address so every
        // launch starts with a completely fresh ocean layout and shark mix.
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

    fn pickSlotModel(self: *Ocean, species: Species) ModelKind {
        return switch (species) {
            // Only ONE colossal whale shark glides deep in the abyss at a time
            // so it stays majestic and never clumps tail-to-nose with a second whale.
            .whale_shark => .whale,
            .curious => .cute,
            .mid_deep => .basking,
            .abyss_deep, .far_deep, .far_mid, .mid_ocean, .near_mid, .near_front => self.pickBackgroundKind(),
        };
    }

    /// Background sharks are mostly the realistic species; the cute model stays a minority.
    fn pickBackgroundKind(self: *Ocean) ModelKind {
        const roll = self.rand();
        return if (roll < 0.40) .hammerhead else if (roll < 0.80) .tiger else .cute;
    }

    fn pickSlotSize(self: *Ocean, species: Species, kind: ModelKind) f32 {
        _ = kind;
        return switch (species) {
            .whale_shark => self.range(1.50, 1.72),
            .abyss_deep => self.range(0.34, 0.42),
            .far_deep => self.range(0.38, 0.45),
            .far_mid => self.range(0.42, 0.49),
            .mid_deep => self.range(1.08, 1.18), // Basking shark: giant-sized, like the whale shark
            .mid_ocean => self.range(0.48, 0.54),
            .near_mid => self.range(0.50, 0.56),
            .near_front => self.range(0.51, 0.57),
            .curious => 0.53,
        };
    }

    fn pickSlotSpeed(self: *Ocean, species: Species, kind: ModelKind) f32 {
        _ = kind;
        return switch (species) {
            .whale_shark => self.range(0.38, 0.46),
            // Far sharks cross the view slowly: the same swim covers fewer pixels farther away.
            .abyss_deep => self.range(0.30, 0.36),
            .far_deep => self.range(0.38, 0.46),
            .far_mid => self.range(0.56, 0.66),
            .mid_deep => self.range(0.38, 0.46), // Basking shark: slow giant, like the whale shark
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
        // Only the basking shark poses its mouth in code; the other models keep their clips.
        if (self.basking_model.loaded) self.basking_model.jaw = jawRigOf(&self.basking_model.model);

        // Ordered strictly back-to-front across 9 depth slots (from abyssal giant
        // whale shark & distant silhouettes to the crisp foreground mouse hero).
        const specs = [_]struct {
            species: Species,
            depth_z: f32,
            fog: f32,
            alpha: f32,
            follow: bool,
        }{
            // Zone 0: Abyssal deep background (behind deep pelagic haze veil).
            // Fog is the water between the camera and the shark: the farthest are pale shapes.
            .{ .species = .abyss_deep, .depth_z = -15.5, .fog = 0.70, .alpha = 0.88, .follow = false },
            .{ .species = .whale_shark, .depth_z = -12.6, .fog = 0.66, .alpha = 0.96, .follow = false },
            .{ .species = .far_deep, .depth_z = -10.4, .fog = 0.58, .alpha = 0.92, .follow = false },
            // Zone 1: Far-mid ocean.
            .{ .species = .far_mid, .depth_z = -7.2, .fog = 0.47, .alpha = 0.95, .follow = false },
            .{ .species = .mid_deep, .depth_z = -4.2, .fog = 0.36, .alpha = 0.97, .follow = false },
            // Zone 2: Mid-near ocean.
            .{ .species = .mid_ocean, .depth_z = -1.6, .fog = 0.24, .alpha = 0.99, .follow = false },
            .{ .species = .near_mid, .depth_z = 0.6, .fog = 0.13, .alpha = 1.0, .follow = false },
            .{ .species = .near_front, .depth_z = 1.8, .fog = 0.07, .alpha = 1.0, .follow = false },
            // Zone 3: Foreground hero (closest to viewer, follows mouse).
            .{ .species = .curious, .depth_z = 3.2, .fog = 0.02, .alpha = 1.0, .follow = true },
        };

        // Shuffle a 3x3 ocean sector grid so EVERY launch is unique AND every
        // shark starts well-dispersed across the viewport (never clumped!).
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
        // Random starting parity so left/right counter-flow is strictly balanced.
        const dir_parity: usize = if (self.rand() < 0.5) 0 else 1;

        for (specs, 0..) |spec, i| {
            const kind = self.pickSlotModel(spec.species);
            const is_giant = isGiant(kind);
            const facing_right = ((i + dir_parity) & 1) == 0;
            const speed_base = self.pickSlotSpeed(spec.species, kind);
            const size = self.pickSlotSize(spec.species, kind);

            const lane_z = spec.depth_z + self.range(-0.35, 0.35);
            // Where the input sits is not known yet: giants make way for it once it shows.
            const band = sharkBand(height, lane_z, size);
            const sec = sectors[i];
            const col: f32 = @floatFromInt(sec % 3);
            const row: f32 = @floatFromInt(sec / 3);
            const sx = ((col + self.range(0.18, 0.82)) / 3.0) * width;
            const sy = band.top + ((row + self.range(0.20, 0.80)) / 3.0) * (band.bottom - band.top);

            const exit_pad: f32 = if (is_giant) 440.0 else 280.0;
            const ex: f32 = if (facing_right) width + exit_pad else -exit_pad;
            // Give non-whale sharks varied diagonal trajectories (climbing, diving, cruising).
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

    fn seedKelp(self: *Ocean) void {
        const tints = [_]u32{ 0x083454, 0x0B4368, 0x0E527C, 0x093D60 };
        // Far forest: faint stalks deep in the haze on both sides.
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
        // Edge stalks: at rest each shows `top_px` above the bottom edge of a 640 px high view,
        // at `ratio` of its width. The outermost two on each side stand nearest and are drawn
        // after the sharks.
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

        // The path: tall stalks on both sides, close enough to sweep past the camera, and low
        // clumps it flies over. All stand behind the resting camera, so none is left at rest.
        const passby_tints = [_]u32{ 0x05223B, 0x072B47, 0x0A3552 };
        const span = intro_travel - 7.0;
        for (&self.passby_kelp, 0..) |*k, i| {
            const low = i % 5 == 4;
            const dist = -1.0 - (@as(f32, @floatFromInt(i)) + self.range(0.1, 0.9)) * span / passby_kelp_count;
            const lateral = if (low) self.range(0.1, 1.2) else self.range(1.3, 3.6);
            // Mostly alternating sides, so both sides of the path stay wooded.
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

    /// Follows a new window size. The water is drawn about the middle of the view at a scale
    /// set by its height (the camera keeps its vertical field of view), so everything swimming
    /// in it is moved the same way and stays where it was in the water.
    /// Carries on with the sharks of the launcher's first frame, which already shows this ocean's
    /// nine slots swimming (src/launcher/sharks.zig): each shark takes the place, heading, kind,
    /// size and speed it has there right now and heads on the way it was going, so the first
    /// frame here continues the last one there.
    fn takeLauncherSharks(self: *Ocean, where: *const fn ([*]shark_outline.Snapshot, u32) callconv(.c) u32) void {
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
            // Its way out of the view along the heading it has, as `init` aims a new shark.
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

    pub fn exciteCurious(self: *Ocean, amount: f32) void {
        for (&self.sharks) |*s| {
            if (s.follows_mouse) {
                s.excitement = @min(1.4, s.excitement + amount);
            }
        }
    }

    /// Launches the cinematic 3D whale-shark full-screen transition over the UI.
    pub fn startTransition(self: *Ocean, now_ns: i64) void {
        self.transition = .{
            .active = true,
            .elapsed = 0,
            .duration = whale_pass_seconds,
            .last_ns = now_ns,
            .just_finished = false,
            .stroke_phase = 0.10,
            .mote_count = 0,
            .mote_acc = 0,
            .wave_acc = 0,
        };
    }

    pub fn isTransitionActive(self: *const Ocean) bool {
        return self.transition.active;
    }

    /// Sends the camera toward `target` (0 the input, 1 the workspace) after `delay` seconds.
    pub fn panTo(self: *Ocean, target: f32, delay: f32) void {
        const at = self.pan.at;
        self.pan = .{ .at = at, .from = at, .to = target, .elapsed = -delay, .moving = at != target };
    }

    /// Where the camera is between the input (0) and the workspace (1).
    pub fn panShare(self: *const Ocean) f32 {
        return self.pan.at;
    }

    /// Where the camera is going: the target of the current move, or where it rests.
    pub fn panTarget(self: *const Ocean) f32 {
        return if (self.pan.moving) self.pan.to else self.pan.at;
    }

    /// Moves the camera along its pan. It waits for the end of the opening flight. Without the
    /// GPU no whale shark passes first, so there is nothing to wait for.
    fn advancePan(self: *Ocean, dt: f32, gpu_active: bool) void {
        const p = &self.pan;
        if (!p.moving or self.intro.phase != .settled) return;
        if (!gpu_active) p.elapsed = @max(p.elapsed, 0);
        p.elapsed += dt;
        if (p.elapsed <= 0) return;
        const u = p.elapsed / pan_seconds;
        const at = if (u >= 1.0) p.to else p.from + (p.to - p.from) * pan_ease.progress(u);
        if (u >= 1.0) p.moving = false;
        self.shiftForPan((at - p.at) * self.width);
        p.at = at;
    }

    /// Moves what lives in the water as the camera moves `dpx` px to the right at the input's
    /// distance: each by its own distance, so the near ones slide by faster than the far ones.
    /// The plankton and marine snow that slide out on one side come back in on the other.
    fn shiftForPan(self: *Ocean, dpx: f32) void {
        if (dpx == 0) return;
        for (&self.sharks) |*s| {
            const d = dpx * composer_rest_dist / @max(cam_z - s.depth_z, 1.0);
            s.x -= d;
            s.target_x -= d;
            s.follow_x -= d;
            s.chase_cx -= d;
        }
        for (&self.schools) |*school| {
            const d = dpx * composer_rest_dist / @max(school.rest_dist, 1.0);
            school.cx -= d;
            for (&school.fish) |*f| f.x -= d;
        }
        for (&self.plankton, 0..) |*p, pi| {
            const dist = if (pi % 3 == 0) plankton_front_dist else plankton_back_dist;
            p.x -= dpx * composer_rest_dist / dist;
            if (p.x < -8) p.x += self.width + 16 else if (p.x > self.width + 8) p.x -= self.width + 16;
        }
        const du = dpx / @max(self.width, 1.0) * panSpan(self.width, self.height);
        const aspect = self.width / @max(self.height, 1.0);
        for (&self.intro_particles) |*p| {
            p.x -= du;
            const half = 1.15 * p.d * @tan(cam_fov_y * 0.5) * aspect;
            if (p.x < -half) p.x += 2.0 * half else if (p.x > half) p.x -= 2.0 * half;
        }
    }

    /// Returns true once, when the launch reaches the point where the UI may appear.
    pub fn takeReveal(self: *Ocean) bool {
        const pending = self.intro.reveal_pending;
        self.intro.reveal_pending = false;
        return pending;
    }

    pub fn pointerMoved(self: *Ocean, x: f32, y: f32, now_ns: i64) void {
        if (self.mouse_active and !self.mouse_in_composer and self.width > 1 and self.height > 1) {
            const dx = x - self.mouse_x;
            const dy = y - self.mouse_y;
            const speed = @sqrt(dx * dx + dy * dy);
            if (speed > 0.5) {
                const inv_w = 1.0 / self.width;
                const inv_h = 1.0 / self.height;
                const amp = -std.math.clamp(0.032 + speed * 0.0040, 0.032, 0.13);
                const radius = std.math.clamp(3.1 + speed * 0.018, 3.1, 4.4);
                self.water.injectStroke(self.mouse_x * inv_w, self.mouse_y * inv_h, x * inv_w, y * inv_h, radius, amp);
            }
        }
        self.mouse_active = true;
        self.last_mouse_ns = now_ns;
        self.mouse_x = x;
        self.mouse_y = y;
    }

    /// A U-turn bulges one turn radius ahead of the shark. It may start only where that bulge
    /// stays in the middle of the window: turning near a screen end is what made sharks circle there.
    fn arcFits(self: *const Ocean, s: *const Shark) bool {
        const radius = s.speed / arcRateOf(s.model_kind);
        const reach = s.x - @sin(s.yaw) * radius * 1.2;
        const w = self.width;
        return s.x > w * 0.35 and s.x < w * 0.65 and reach > w * 0.25 and reach < w * 0.75;
    }

    /// The pointer left the window: stop chasing its last position at once.
    pub fn pointerLeft(self: *Ocean) void {
        self.mouse_active = false;
    }

    pub fn pointerDown(self: *Ocean, x: f32, y: f32) void {
        for (&self.sharks) |*s| {
            if (s.life != .active or isGiant(s.model_kind)) continue;
            const dx = x - s.x;
            const dy = y - s.y;
            if (dx * dx + dy * dy < 155 * 155) {
                s.turn_dir *= -1;
                s.excitement = @min(1.4, s.excitement + 0.95);
                if (s.follows_mouse) {
                    // Startled: it turns and circles the other way.
                    s.orbit_dir = -s.orbit_dir;
                } else {
                    // Playful reaction: bank away or burst forward in open water!
                    s.style = if (self.rand() < 0.55 and self.arcFits(s)) .arc_turn else .burst_glide;
                    s.arc_active = true;
                    s.style_timer = self.range(1.6, 2.8);
                }
            }
        }
    }

    pub fn update(self: *Ocean, dt: f32) void {
        const d = std.math.clamp(dt, 0.0, 0.05);
        self.time += d;
        self.water.update(d);

        const px_per_unit = @max(self.height / (2.0 * cam_z * @tan(cam_fov_y * 0.5)), 24.0);
        // Seconds since the pointer last moved; before the first paint gives us a clock, it counts as fresh.
        const idle_s: f32 = if (self.last_ns == 0) 0 else @as(f32, @floatFromInt(self.last_ns - self.last_mouse_ns)) / std.time.ns_per_s;
        const mouse_recent = self.mouse_active and idle_s < follow_leave_after_seconds;
        const fatigue = std.math.clamp((idle_s - follow_tired_after_seconds) / (follow_leave_after_seconds - follow_tired_after_seconds), 0.0, 1.0);
        for (&self.sharks) |*s| self.updateShark(s, d, px_per_unit, mouse_recent, fatigue);

        for (&self.schools) |*school| self.updateSchool(school, d);
        for (&self.plankton) |*p| {
            p.y -= p.vy * d;
            p.x += @sin(self.time * 0.7 + p.drift) * 8 * d;
            if (p.y < -8) {
                p.y = self.height + 8;
                p.x = self.range(0, self.width);
            }
            if (p.x < -8) p.x = self.width + 8;
            if (p.x > self.width + 8) p.x = -8;
        }
    }

    fn countOffscreenSharks(self: *const Ocean) usize {
        var count: usize = 0;
        for (&self.sharks) |*s| {
            if (s.life == .dormant) count += 1;
        }
        return count;
    }

    fn updateShark(self: *Ocean, s: *Shark, dt: f32, px_per_unit: f32, mouse_recent: bool, fatigue: f32) void {
        // During the opening flight the view is wider than at rest: no shark chases the pointer
        // or leaves, so none vanishes while it is still in sight.
        const at_rest = self.intro.phase == .settled;
        const wants_mouse = s.follows_mouse and mouse_recent and !self.mouse_in_composer and at_rest;
        const anchor = chaseAim(self.mouse_x, self.mouse_y, self.width, self.height);
        const is_giant = isGiant(s.model_kind);
        stepMouth(s, self.width, self.height, dt);

        // Dormant sharks stay completely frozen except for the respawn countdown.
        if (s.life == .dormant) {
            if (wants_mouse) {
                self.reenterToward(s, anchor.x, anchor.y);
            } else {
                s.offscreen_timer -= dt;
                // A pointer-follow shark that swam out toward the input stays away until the pointer comes back.
                if (s.offscreen_timer <= 0 and !(s.follows_mouse and self.mouse_in_composer)) {
                    self.spawnOffscreenEntry(s);
                }
                return;
            }
        }

        // Off-screen grace period: drift lightly for 1.5 s without AI, separation,
        // RNG, or animation blends before suspending into `dormant`.
        if (s.life == .grace) {
            if (wants_mouse) {
                self.reenterToward(s, anchor.x, anchor.y);
            } else {
                s.offscreen_timer -= dt;
                const cos_p = @cos(s.pitch);
                const dir_x = -@sin(s.yaw) * cos_p;
                const dir_y = -@sin(s.pitch);
                s.x += dir_x * s.speed * dt;
                s.y += dir_y * s.speed * dt;

                const m = sharkMargins(is_giant);
                if (s.x >= -m.x and s.x <= self.width + m.x and s.y >= -m.y and s.y <= self.height + m.y) {
                    s.life = .active;
                    s.offscreen_timer = 0;
                    return;
                }

                if (s.offscreen_timer <= 0) {
                    if (is_giant) {
                        s.life = .dormant;
                        s.offscreen_timer = self.range(0.35, 1.35);
                    } else {
                        const already_out = self.countOffscreenSharks();
                        s.life = .dormant;
                        s.offscreen_timer = if (already_out >= 3) self.range(0.05, 0.22) else self.range(0.12, 0.65);
                    }
                }
                return;
            }
        }

        // The pointer-follow weight eases over `follow_blend_seconds` in both directions,
        // so every follow-gated limit below changes gradually when the pointer engages or leaves.
        const fm = moveToward(s.follow_mix, if (wants_mouse) 1.0 else 0.0, dt / follow_blend_seconds);
        s.follow_mix = fm;

        s.excitement *= 1.0 - 0.85 * dt;
        s.style_phase += dt;

        var speed_mul: f32 = s.cruise_speed_mul;
        var override_yaw_rate: ?f32 = null;
        var chase_speed: ?f32 = null;

        if (wants_mouse) {
            s.arc_active = false;
            // Called back while leaving, the shark keeps its heading for a moment but no longer
            // aims toward the viewer: it turns back into the water to its own depth.
            if (s.leaving) s.target_dz = 0;
            s.leaving = false;
            chase_speed = self.stepChase(s, anchor, dt, fatigue, px_per_unit);
        } else if (fm > 0.0 or s.leaving) {
            if (!s.leaving) {
                // Pointer gone, or in the input: the shark swims out of the window across the
                // screen at its own depth, on to the side it is heading, instead of turning toward
                // the stale pointer position or hanging by the input. Facing the viewer it takes
                // the nearer side: heading on toward the viewer, it would swim on the spot and
                // never leave.
                const hx = -@sin(s.yaw);
                const side: f32 = if (@abs(hx) > 0.3) std.math.sign(hx) else if (s.x < self.width * 0.5) -1.0 else 1.0;
                s.target_x = if (side > 0) self.width + 700.0 else -700.0;
                s.target_y = s.y;
                s.target_dz = 0;
            }
            s.chase_engaged = false;
            // Steering takes the coast target alone, so the stale chase point cannot pull the shark back.
            s.follow_x = s.target_x;
            s.follow_y = s.target_y;
            s.follow_dz = s.target_dz;
            s.leaving = true;
        } else {
            s.target_timer -= dt;
            s.style_timer -= dt;
            // Varied open-ocean AI behaviors: straight crossings, graceful C-turns,
            // lazy S-weaves, burst-and-glide bursts, and wide underwater loops.
            const in_view = s.x > self.width * 0.16 and s.x < self.width * 0.84 and s.y > self.height * 0.14 and s.y < self.height * 0.86;
            switch (s.style) {
                .cruise => {
                    // Steady straight / gently diagonal ocean crossing right off-screen.
                    if (in_view and s.style_timer <= 0) {
                        // Occasionally decide mid-crossing to turn or weave for variety.
                        const roll = self.rand();
                        if (is_giant) {
                            if (roll < 0.28 and self.arcFits(s)) {
                                s.style = .arc_turn;
                                s.arc_active = true;
                                s.turn_dir = if (self.rand() < 0.5) 1.0 else -1.0;
                                s.style_timer = self.range(3.8, 6.0);
                            } else {
                                s.style_timer = self.range(6.5, 11.0);
                            }
                        } else if (roll < 0.30 and self.arcFits(s)) {
                            s.style = .arc_turn;
                            s.arc_active = true;
                            s.turn_dir = if (self.rand() < 0.5) 1.0 else -1.0;
                            s.style_timer = self.range(1.8, 3.1);
                        } else if (roll < 0.50) {
                            s.style = .weave;
                            s.style_timer = self.range(3.5, 6.0);
                        } else {
                            s.style_timer = self.range(4.0, 7.0);
                        }
                    }
                },
                .arc_turn => {
                    if (!s.arc_active and in_view and self.arcFits(s)) {
                        s.arc_active = true;
                        s.style_timer = if (is_giant) self.range(3.6, 5.6) else self.range(1.7, 3.0);
                    }
                    if (s.arc_active) {
                        // Smooth continuous banking C-turn!
                        const arc_rate = arcRateOf(s.model_kind);
                        override_yaw_rate = s.turn_dir * arc_rate;
                        // Gentle vertical drift while curving.
                        s.target_y = s.y + @sin(s.style_phase * 1.1) * 55.0;
                        s.target_dz = @cos(s.style_phase * 0.9) * 0.65;
                        speed_mul *= 0.94;
                        if (s.style_timer <= 0) {
                            // Finish the turn and cruise straight along the new heading off-screen!
                            s.arc_active = false;
                            s.style = .cruise;
                            s.style_timer = self.range(4.5, 8.0);
                            self.setForwardExitTarget(s);
                        }
                    }
                },
                .weave => {
                    // Lazy sinusoidal S-weave across the ocean.
                    const wave_y = @sin(s.style_phase * 1.25) * 145.0;
                    s.target_y = std.math.clamp(s.y + wave_y * 0.45, 95.0, @max(140.0, self.height - 95.0));
                    s.target_dz = @cos(s.style_phase * 1.05) * 0.70;
                    speed_mul *= 0.92 + 0.14 * @sin(s.style_phase * 1.6);
                    if (s.style_timer <= 0) {
                        s.style = .cruise;
                        s.style_timer = self.range(4.0, 7.0);
                        self.setForwardExitTarget(s);
                    }
                },
                .burst_glide => {
                    // Energetic burst (SwimFast) followed by a serene coasting glide!
                    const cycle = @mod(s.style_phase, 4.2);
                    if (cycle < 1.45) {
                        speed_mul *= 1.52;
                        s.excitement = @max(s.excitement, 0.78);
                    } else {
                        speed_mul *= 0.72;
                    }
                    if (s.style_timer <= 0) {
                        s.style = .cruise;
                        s.style_timer = self.range(4.0, 7.0);
                        self.setForwardExitTarget(s);
                    }
                },
            }
        }

        // Organic screen-space & depth-aware separation so sharks naturally glide
        // around each other across the open ocean instead of bunching into clumps.
        var sep_x: f32 = 0;
        var sep_y: f32 = 0;
        if (!is_giant and fm < 1.0 and !s.leaving) {
            for (&self.sharks) |*other| {
                if (other == s or other.life != .active) continue;
                const z_gap = @abs(other.lane_z - s.lane_z);
                const min_sep: f32 = if (isGiant(other.model_kind))
                    250.0
                else if (z_gap <= 5.5)
                    300.0
                else
                    205.0;
                const ox = s.x - other.x;
                const oy = s.y - other.y;
                const d2 = ox * ox + oy * oy;
                if (d2 > 1.0 and d2 < min_sep * min_sep) {
                    const dist = @sqrt(d2);
                    const weight: f32 = if (isGiant(other.model_kind)) 160.0 else if (z_gap <= 5.5) 260.0 else 145.0;
                    const push = (1.0 - dist / min_sep) * weight;
                    sep_x += (ox / dist) * push;
                    sep_y += (oy / dist) * push;
                }
            }
        }

        // Subtle living ocean-current drift so even straight cruises curve organically.
        const organic_drift_y: f32 =
            @sin(self.time * (if (is_giant) @as(f32, 0.42) else 0.78) + s.wag_phase * 0.25) *
            (if (is_giant) @as(f32, 34.0) else 28.0);

        // A roaming shark keeps to its swim band, under the surface and over the seafloor at its
        // distance; one leaving after a chase holds its course out of the window.
        var roam_y = s.target_y + sep_y + organic_drift_y;
        var out_of_band = false;
        if (!s.leaving) {
            const rows = self.swimRows(s);
            roam_y = std.math.clamp(roam_y, rows.top, rows.bottom);
            out_of_band = fm == 0 and (s.y < rows.top or s.y > rows.bottom);
        }

        // True 3D nose-first steering:
        // Forward vector = (-sin(yaw)*cos(pitch), -sin(pitch), -cos(yaw)*cos(pitch)).
        // Keep front_bias small for roaming sharks & whale sharks so their noses
        // point directly along their real swimming trajectory (zero crab-walk!).
        // Steering aims at the roaming target blended toward the pointer target by `fm`.
        const steer_x = mix(s.target_x, s.follow_x, fm);
        const steer_dz = mix(s.target_dz, s.follow_dz, fm);
        const dx = (steer_x + sep_x * (1.0 - fm)) - s.x;
        const dy = mix(roam_y, s.follow_y, fm) - s.y;
        const raw_dz_px = (steer_dz - s.dz) * px_per_unit;
        // A leaving shark keeps its heading: the nose-first bias would curve it round toward its tail.
        // A chaser follows its circle exactly: a bias toward the viewer would bend it.
        const front_bias_px = if (s.leaving) 0.0 else if (is_giant) @abs(dx) * 0.08 else @abs(dx) * mix(0.13, 0.0, fm);
        const steer_dz_px = raw_dz_px + front_bias_px;
        const horiz_dist = @sqrt(dx * dx + steer_dz_px * steer_dz_px);

        const max_yaw_rate: f32 = if (is_giant) 0.68 else mix(2.75, chase_max_yaw_rate, fm);
        const target_yaw_rate = if (override_yaw_rate) |rate|
            std.math.clamp(rate, -max_yaw_rate, max_yaw_rate)
        else blk: {
            const desired_yaw = if (horiz_dist > 18.0) std.math.atan2(-dx, -steer_dz_px) else s.yaw;
            const yaw_err = normalizeAngle(desired_yaw - s.yaw);
            break :blk std.math.clamp(yaw_err * (if (is_giant) @as(f32, 1.45) else 3.1), -max_yaw_rate, max_yaw_rate);
        };
        s.yaw_rate += (target_yaw_rate - s.yaw_rate) * @min(1.0, (if (is_giant) @as(f32, 3.2) else 7.8) * dt);
        s.yaw = normalizeAngle(s.yaw + s.yaw_rate * dt);

        // Full natural climbing & diving pitch (-dy because screen Y increases downward).
        const max_pitch: f32 = if (is_giant)
            (if (out_of_band) giant_return_pitch else 0.16)
        else
            mix(0.48, chase_max_pitch, fm);
        // Out of its band, a roaming shark heads back at a steady slope instead of over its whole crossing.
        const pitch_run = if (out_of_band) @min(horiz_dist, 260.0) else horiz_dist;
        const roam_pitch = std.math.atan2(-dy, @max(pitch_run, 56.0));
        // Speeds are pixels per second at the shark's lane; nearer than its lane the same swim
        // covers more of the screen, so a shark coming at the viewer sweeps past faster.
        const near_k = (cam_z - s.lane_z) / @max(cam_z - s.depth_z, 1.0);
        // A chaser points its nose along the climb that takes it to the pointer's height.
        const climb_speed = chaseClimbSpeed(dy);
        const climb_pitch = std.math.asin(std.math.clamp(-climb_speed / @max(s.speed * near_k, 1.0), -1.0, 1.0));
        const desired_pitch = std.math.clamp(mix(roam_pitch, climb_pitch, fm), -max_pitch, max_pitch);
        const pitch_err = desired_pitch - s.pitch;
        const max_pitch_rate: f32 = if (is_giant) 0.65 else mix(2.35, 2.6, fm);
        const target_pitch_rate = std.math.clamp(pitch_err * (if (is_giant) @as(f32, 1.6) else 3.8), -max_pitch_rate, max_pitch_rate);
        s.pitch_rate += (target_pitch_rate - s.pitch_rate) * @min(1.0, (if (is_giant) @as(f32, 3.2) else 7.5) * dt);
        // A limit that tightens (a chase called off, a giant back in its rows) is reached by
        // turning: beyond it the nose may only come back, so it never snaps.
        const pitch_bound = @max(max_pitch, @abs(s.pitch));
        s.pitch = std.math.clamp(s.pitch + s.pitch_rate * dt, -pitch_bound, pitch_bound);

        // Lively, responsive swimming speed with natural burst-and-glide cadence.
        const turn_norm = std.math.clamp(s.yaw_rate / max_yaw_rate, -1.0, 1.0);
        const pitch_norm = std.math.clamp(s.pitch_rate / max_pitch_rate, -1.0, 1.0);
        const turn_abs = @abs(turn_norm);
        const glide_pulse = if (is_giant)
            0.94 + 0.08 * @sin(self.time * 0.55 + s.wag_phase * 0.25)
        else
            0.92 + 0.12 * @sin(self.time * 0.90 + s.wag_phase * 0.25);
        const dist_2d = @sqrt(dx * dx + dy * dy);
        // Bursts scale with the shark's own pace, so a far shark does not dart across the view.
        const roam_speed = s.base_speed * 165 * speed_mul * glide_pulse + s.excitement * 72 * @min(s.base_speed, 1.0);
        const pursuit_speed = chase_speed orelse @min(450, @max(210, dist_2d * 2.15)) + s.excitement * 85;
        const base_target_speed = mix(roam_speed, pursuit_speed, fm);
        // A chaser slows into its turns and speeds out of them, but keeps the pace its climb needs.
        const climb_pace = @min(@abs(climb_speed) / @sin(chase_climb_pitch), base_target_speed);
        const target_speed = @max(base_target_speed * (1.0 - mix(0.14, 0.32, fm) * turn_abs), fm * climb_pace);
        s.speed += (target_speed - s.speed) * @min(1.0, (if (is_giant) @as(f32, 2.2) else 4.8) * dt);

        // Move strictly along the true 3D nose direction — no invisible walls!
        const cos_p = @cos(s.pitch);
        const sin_p = @sin(s.pitch);
        const dir_x = -@sin(s.yaw) * cos_p;
        const dir_y = -sin_p;
        const dir_z = -@cos(s.yaw) * cos_p;
        s.x += dir_x * s.speed * near_k * dt;
        s.y += (dir_y * s.speed * near_k + @sin(s.wag_phase * 0.45) * (if (is_giant) @as(f32, 4.0) else 5.0)) * dt;
        // Every shark moves in depth at `depth_speed_share` of its swim and keeps near its lane;
        // the pointer-follow shark, nearest the viewer, keeps closer to it whatever it does.
        // Limits that tighten are reached by swimming back, never snapped, so a shark's size never jumps.
        const circling: f32 = if (s.leaving) 0.0 else fm;
        const depth_limit = if (s.follows_mouse) chase_depth_max else roam_depth_max;
        const dz_lo = @min(-depth_limit, s.dz);
        const dz_hi = @max(depth_limit, s.dz);
        s.dz += dir_z * s.speed * depth_speed_share / px_per_unit * dt;
        s.dz -= s.dz * @min(1.0, 0.85 * (1.0 - circling) * dt);
        s.dz = std.math.clamp(s.dz, dz_lo, dz_hi);
        s.depth_z = s.lane_z + s.dz;

        // Smooth body banking + 27-bone TurnLeft/TurnRight clip + real-time
        // horizontal C-curve, organic serpentine wave, and vertical climb/dive arch!
        const whale_sway: f32 = if (is_giant) @sin(s.stroke_phase * std.math.tau) * 0.11 else 0.0;
        s.bank += ((turn_norm + whale_sway * 0.35) - s.bank) * @min(1.0, (if (is_giant) @as(f32, 3.0) else 7.0) * dt);
        // The body curls into a turn and relaxes out of it: the pose follows the turn
        // relative to its long-run average, so a sustained orbit keeps the tail swinging
        // about the centreline instead of parked on one side.
        s.turn_avg += (turn_norm - s.turn_avg) * @min(1.0, dt);
        const lean = std.math.clamp(turn_norm - s.turn_avg, -1.0, 1.0);
        s.turn_blend += (lean - s.turn_blend) * @min(1.0, (if (is_giant) @as(f32, 3.4) else 7.2) * dt);
        s.spine_bend += ((lean * (if (is_giant) @as(f32, 0.42) else 0.55) + whale_sway) - s.spine_bend) * @min(1.0, 6.5 * dt);
        s.spine_pitch += (pitch_norm * (if (is_giant) @as(f32, 0.35) else 0.70) - s.spine_pitch) * @min(1.0, 6.5 * dt);

        const fast_target = if (is_giant)
            @as(f32, 0.0)
        else
            std.math.clamp((s.speed - 210.0) / 160.0 + s.excitement * 0.55, 0.0, 1.0);
        // Keep full fluid Swim amplitude on the whale shark (never stiffen it with IdleFloat!).
        const idle_target = if (is_giant)
            @as(f32, 0.0)
        else
            std.math.clamp((135.0 - s.speed) / 60.0, 0.0, 0.42);
        s.fast_blend += (fast_target - s.fast_blend) * @min(1.0, 4.8 * dt);
        s.idle_blend += (idle_target - s.idle_blend) * @min(1.0, 3.5 * dt);

        s.wag_phase += (if (is_giant) (3.4 + s.speed * 0.010) else (5.8 + s.speed * 0.016 + s.excitement * 4.0)) * dt;
        // Fluid, organic rhythmic tail sweeps for the whale shark (~2.8s/cycle);
        // lively tail beats matched to speed for smaller sharks.
        const beats_per_sec = if (is_giant)
            0.62 + (s.speed / 240.0) * 0.34
        else
            0.88 + (s.speed / 280.0) * 0.92 + s.fast_blend * 0.35 + @abs(s.turn_blend) * 0.16;
        s.stroke_phase += dt * beats_per_sec;

        // Open-ocean exit detection: once a roaming shark swims cleanly past the
        // viewport edge heading outward, enter the 1.5 s grace period before sleeping.
        if (!wants_mouse and at_rest) {
            const m = sharkMargins(is_giant);
            const outside = s.x < -m.x or s.x > self.width + m.x or s.y < -m.y or s.y > self.height + m.y;
            const far_outside = s.x < -(m.x + 180.0) or s.x > self.width + m.x + 180.0 or s.y < -(m.y + 160.0) or s.y > self.height + m.y + 160.0;
            const outward = (s.x - self.width * 0.5) * dir_x + (s.y - self.height * 0.5) * dir_y > 0.0;
            if ((outside and outward) or far_outside) {
                s.life = .grace;
                s.leaving = false;
                s.offscreen_timer = offscreen_grace_seconds;
            }
        }
    }

    /// One step of the pointer chase: the chaser loops round the pointer (see `chase_orbit_share`).
    /// Sets the steering target (`follow_*`) and returns the speed to swim at.
    fn stepChase(self: *Ocean, s: *Shark, aim: Point, dt: f32, fatigue: f32, px_per_unit: f32) f32 {
        const h = self.height;
        if (!s.chase_engaged) {
            s.chase_cx = aim.x;
            s.chase_cy = aim.y;
            s.chase_engaged = true;
        }
        const follow_k = @min(1.0, dt / chase_center_seconds);
        s.chase_cx += (aim.x - s.chase_cx) * follow_k;
        s.chase_cy += (aim.y - s.chase_cy) * follow_k;

        // The loop, wide across the screen and shallow in depth, narrowed across near a side edge
        // so the shark keeps in view.
        const radius = chase_orbit_share * h;
        const edge = chaseInset(h).x;
        const rx_min = chase_orbit_min_share * radius;
        const cx = insideBand(s.chase_cx, edge + rx_min, self.width);
        const rx = std.math.clamp(@min(cx - edge, self.width - edge - cx), rx_min, radius);
        const rz = chase_depth_share * radius;
        // Pixels of swim that carry the shark one scene unit in depth.
        const depth_px = px_per_unit / depth_speed_share;

        // Where the shark is, in radii of the loop, seen from above: across and in depth, both
        // measured in pixels of swim.
        const ex = (s.x - cx) / rx;
        const ez = s.dz * depth_px / rz;
        const r2 = ex * ex + ez * ez;
        const r = @sqrt(r2);
        const head_x = -@sin(s.yaw);
        const head_z = -@cos(s.yaw);
        // Coming from afar it loops the way it is already turning round the pointer, so it
        // swims into the loop instead of turning back onto it.
        if (r > 2.0) {
            const along = (head_x / rx) * -ez + (head_z / rz) * ex;
            if (@abs(along) > 1e-4) s.orbit_dir = std.math.sign(along);
        }
        // Guidance field of the loop: straight in from afar, along it once there, every
        // direction changing smoothly with the position, so the swim has no corners.
        var vx = head_x;
        var vz = head_z;
        if (r > 0.05) {
            const radial = -(r2 - 1.0) / ((r2 + 1.0) * r);
            const tangent = s.orbit_dir * 2.0 / (r2 + 1.0);
            vx = (radial * ex - tangent * ez) * rx;
            vz = (radial * ez + tangent * ex) * rz;
        }
        // Close to a side edge it turns along the glass instead of pressing into it, so the
        // brake there never holds it up.
        const limit = 0.5 * follow_body_half_x * h;
        const ahead_room = if (vx > 0) self.width - limit - s.x else s.x - limit;
        vx *= std.math.clamp(ahead_room / (0.1 * h), 0.0, 1.0);
        const len = @max(@sqrt(vx * vx + vz * vz), 1e-4);
        const lead: f32 = 200.0;
        s.follow_x = s.x + vx / len * lead;
        s.follow_dz = s.dz + vz / len * lead / px_per_unit;
        // Level loop at the pointer's height, with a slow rise and fall.
        s.follow_y = s.chase_cy + @sin(self.time * 0.55) * 0.018 * h;

        // Faster the farther it is from its loop; calm on it, and calmer when tired. The distance
        // is measured in pixels from the centre outward, so the shallow depth of the loop does not
        // count a wide turn at its end as far off. For the pointer's height it swims fast enough
        // to climb at `chase_climb_pitch`, beating its tail hard on a long swoop.
        const off_circle = if (r > 1.0) (1.0 - 1.0 / r) * @sqrt(ex * ex * rx * rx + ez * ez * rz * rz) else 0.0;
        const off_row = s.y - s.chase_cy;
        if (@sqrt(off_circle * off_circle + off_row * off_row) > 0.3 * h) s.excitement = @max(s.excitement, 0.65);
        s.excitement = @max(s.excitement, 0.2 * (1.0 - fatigue));
        const climb = @abs(chaseClimbSpeed(s.follow_y - s.y)) / @sin(chase_climb_pitch);
        const speed = std.math.clamp(@max(chase_orbit_speed + 1.2 * off_circle, climb), chase_orbit_speed, chase_max_speed);
        // Across, it slows down before a side edge, as a fish does at the glass, and turns there;
        // it may still climb or dive there at full speed.
        const across = -@sin(s.yaw) * @cos(s.pitch);
        const room = if (across > 0) self.width - limit - s.x else s.x - limit;
        const cap = if (@abs(across) > 0.15) (40.0 + 1.6 * @max(room, 0.0)) / @abs(across) else std.math.inf(f32);
        return @min((speed + s.excitement * 50) * (1.0 - 0.4 * fatigue), cap);
    }

    /// Rows a shark keeps to: its swim band, and for a giant keeping clear of the input, the
    /// part of the band below the input deep enough that its whole body shows.
    fn swimRows(self: *const Ocean, s: *const Shark) Rows {
        const band = sharkBand(self.height, s.lane_z, s.size);
        if (!s.clear_of_input) return band;
        const input = self.input_rows orelse return band;
        const top = @max(band.top, input.bottom + giant_half_body * s.size * laneUnitPx(self.height, s.lane_z));
        return .{ .top = @min(top, band.bottom), .bottom = band.bottom };
    }

    fn setForwardExitTarget(self: *Ocean, s: *Shark) void {
        var hx = -@sin(s.yaw);
        if (@abs(hx) < 0.35) hx = if (hx >= 0) 0.55 else -0.55;
        const hy = -@sin(s.pitch);
        const len = @max(@sqrt(hx * hx + hy * hy), 0.15);
        const dist = @max(self.width, self.height) + 420.0;
        s.target_x = s.x + (hx / len) * dist;
        const rows = self.swimRows(s);
        s.target_y = std.math.clamp(s.y + (hy / len) * dist * 0.55 + self.range(-85.0, 85.0), rows.top, rows.bottom);
        s.target_dz = self.range(-0.45, 0.45);
    }

    fn reenterToward(self: *Ocean, s: *Shark, tx: f32, ty: f32) void {
        const from_left = tx < self.width * 0.5;
        s.x = if (from_left) -175.0 else self.width + 175.0;
        s.y = std.math.clamp(ty + self.range(-90.0, 90.0), 80.0, @max(120.0, self.height - 80.0));
        s.dz = 0;
        s.depth_z = s.lane_z;
        const dx = tx - s.x;
        const dy = ty - s.y;
        const front_bias = @abs(dx) * 0.28;
        s.yaw = std.math.atan2(-dx, -front_bias);
        s.pitch = std.math.clamp(std.math.atan2(-dy, @max(@abs(dx), 60.0)), -0.45, 0.45);
        s.yaw_rate = 0;
        s.pitch_rate = 0;
        s.bank = 0;
        s.turn_blend = 0;
        s.spine_bend = 0;
        s.spine_pitch = 0;
        s.speed = s.base_speed * 195.0;
        s.life = .active;
        s.offscreen_timer = 0;
        s.arc_active = false;
        s.follow_x = tx;
        s.follow_y = ty;
        s.follow_mix = 1.0;
        s.chase_engaged = false;
        s.turn_avg = 0;
    }

    fn minClearanceToOthers(self: *const Ocean, s: *const Shark, cx: f32, cy: f32) f32 {
        var best: f32 = 1e9;
        for (&self.sharks) |*other| {
            if (other == s or other.life != .active) continue;
            const dx = cx - other.x;
            const dy = cy - other.y;
            // Weight Y distance slightly higher so sharks spread nicely vertically too.
            const d = @sqrt(dx * dx + dy * dy * 1.6);
            if (d < best) best = d;
        }
        return best;
    }

    fn spawnOffscreenEntry(self: *Ocean, s: *Shark) void {
        const w = @max(self.width, 320.0);

        // Freshly randomize species, size & speed on every new ocean arrival!
        const kind = self.pickSlotModel(s.species);
        s.model_kind = kind;
        s.size = self.pickSlotSize(s.species, kind);
        s.base_speed = self.pickSlotSpeed(s.species, kind);

        const is_giant = isGiant(kind);
        const pad_x: f32 = if (is_giant) 360.0 else 185.0;
        const exit_x: f32 = if (is_giant) 460.0 else 280.0;

        // Balance counter-flow: count active sharks heading right vs left so
        // the ocean always has natural opposing traffic and crossing diagonals!
        var right_count: usize = 0;
        var left_count: usize = 0;
        for (&self.sharks) |*other| {
            if (other == s or other.life != .active) continue;
            if (-@sin(other.yaw) >= 0.0) right_count += 1 else left_count += 1;
        }
        const go_right = if (right_count < left_count)
            (self.rand() < 0.82)
        else if (left_count < right_count)
            (self.rand() < 0.18)
        else
            (self.rand() < 0.50);

        // Sample 8 candidate entry trajectories and pick the one farthest from
        // all currently visible sharks so new arrivals never clump together!
        // Sharks come in from the sides only: above the window is the surface, below it the
        // seafloor. They keep to the swim band of their depth lane; most giants keep below the input.
        s.clear_of_input = is_giant and self.rand() < giant_clear_share;
        const band = self.swimRows(s);
        const band_h = band.bottom - band.top;
        const sx: f32 = if (go_right) -pad_x else w + pad_x;
        const ex: f32 = if (go_right) w + exit_x else -exit_x;
        var sy: f32 = band.top + band_h * 0.5;
        var ey: f32 = sy;
        var best_clear: f32 = -1.0;
        var attempt: usize = 0;
        while (attempt < 8) : (attempt += 1) {
            var cy: f32 = 0;
            var ty: f32 = 0;
            if (is_giant) {
                cy = band.top + self.range(0.2, 0.8) * band_h;
                ty = std.math.clamp(cy + self.range(-120.0, 120.0), band.top, band.bottom);
            } else if (self.rand() < 0.5) {
                // Level or gently climbing or diving crossing.
                cy = band.top + self.rand() * band_h;
                ty = std.math.clamp(cy + self.range(-160.0, 160.0), band.top, band.bottom);
            } else {
                // Diagonal crossing from the upper part of the band to the lower, or back.
                const from_top = self.rand() < 0.5;
                cy = band.top + (if (from_top) self.range(0.0, 0.3) else self.range(0.7, 1.0)) * band_h;
                ty = band.top + (if (from_top) self.range(0.65, 1.0) else self.range(0.0, 0.35)) * band_h;
            }

            const clear = self.minClearanceToOthers(s, sx, cy);
            if (clear > best_clear) {
                best_clear = clear;
                sy = cy;
                ey = ty;
            }
        }

        // Pick a varied swimming style for this crossing!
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

        s.x = sx;
        s.y = sy;
        s.dz = self.range(-0.35, 0.35);
        s.depth_z = s.lane_z + s.dz;
        s.target_x = ex;
        s.target_y = ey;
        s.target_dz = self.range(-0.55, 0.55);

        // Align nose cleanly with entry trajectory so entry is 100% seamless.
        const dx = ex - sx;
        const dy = ey - sy;
        const front_bias = @abs(dx) * (if (is_giant) @as(f32, 0.08) else 0.12);
        const hdist = @sqrt(dx * dx + front_bias * front_bias);
        s.yaw = std.math.atan2(-dx, -front_bias);
        const max_p: f32 = if (is_giant) 0.14 else 0.40;
        s.pitch = std.math.clamp(std.math.atan2(-dy, @max(hdist, 70.0)), -max_p, max_p);
        s.yaw_rate = 0;
        s.pitch_rate = 0;
        s.bank = 0;
        s.turn_blend = 0;
        s.spine_bend = 0;
        s.spine_pitch = 0;

        s.style = style;
        s.arc_active = false;
        s.follow_mix = 0;
        s.turn_avg = 0;
        s.turn_dir = if (self.rand() < 0.5) 1.0 else -1.0;
        s.cruise_speed_mul = self.range(0.86, 1.18);
        s.style_phase = self.range(0, std.math.tau);
        s.style_timer = self.range(3.0, 6.2);
        s.speed = s.base_speed * 165.0 * s.cruise_speed_mul;
        s.life = .active;
        s.offscreen_timer = 0;
        s.mouth = 0;
    }

    fn updateSchool(self: *Ocean, school: *School, dt: f32) void {
        school.angle += @sin(self.time * 0.45 + @as(f32, @floatFromInt(school.fish.len))) * 0.32 * dt;
        school.cx += @cos(school.angle) * school.speed * dt;
        school.cy += @sin(school.angle) * school.speed * dt;
        if (school.cx < -120) school.cx = self.width + 120;
        if (school.cx > self.width + 120) school.cx = -120;
        // Fish keep under the surface and over the seafloor at their distance.
        const band = schoolBand(school, self.height);
        if (school.cy < band.top) school.angle += 0.6 * dt;
        if (school.cy > band.bottom) school.angle -= 0.6 * dt;

        for (&school.fish) |*f| {
            const tx = school.cx + f.ox + @sin(self.time * 1.9 + f.phase) * 14;
            const ty = school.cy + f.oy + @cos(self.time * 2.1 + f.phase) * 9;
            var ax = (tx - f.x) * 2.4;
            var ay = (ty - f.y) * 2.4;
            if (!self.mouse_in_composer) {
                const mdx = f.x - self.mouse_x;
                const mdy = f.y - self.mouse_y;
                const md = @sqrt(mdx * mdx + mdy * mdy);
                if (md < 96 and md > 0.1) {
                    ax += mdx / md * 84;
                    ay += mdy / md * 84;
                }
            }
            f.vx = f.vx * 0.88 + ax * dt;
            f.vy = f.vy * 0.88 + ay * dt;
            const spd = @sqrt(f.vx * f.vx + f.vy * f.vy);
            if (spd > 190) {
                f.vx = f.vx / spd * 190;
                f.vy = f.vy / spd * 190;
            }
            f.x += f.vx * dt;
            f.y += f.vy * dt;
        }
    }
};

/// Linear blend from `a` (t = 0) to `b` (t = 1).
fn mix(a: f32, b: f32, t: f32) f32 {
    return a + (b - a) * t;
}

/// Moves `value` toward `goal` by at most `step`.
fn moveToward(value: f32, goal: f32, step: f32) f32 {
    if (value < goal) return @min(goal, value + step);
    return @max(goal, value - step);
}

fn normalizeAngle(a: f32) f32 {
    return std.math.atan2(@sin(a), @cos(a));
}

// ---------------------------------------------------------------------------
// Painting
// ---------------------------------------------------------------------------

const PaintCamera = struct {
    aspect: f32,
    cam_eye: model3d.Vec3,
    view_proj: model3d.Mat4,
    tan_half_fov: f32,

    /// The camera `pull` units behind its resting point at `cam_z`, looking down -z.
    fn init(width: f32, height: f32, pull: f32) PaintCamera {
        const aspect = if (height > 0) width / height else 1.0;
        const cam_eye = model3d.Vec3{ .x = 0, .y = 0, .z = cam_z + pull };
        const view = model3d.Mat4.lookAt(cam_eye, .{ .x = 0, .y = 0, .z = pull }, .{ .x = 0, .y = 1, .z = 0 });
        const proj = model3d.Mat4.perspectiveDx11(cam_fov_y, aspect, 0.5, 60.0 + pull);
        return .{
            .aspect = aspect,
            .cam_eye = cam_eye,
            .view_proj = model3d.Mat4.mul(proj, view),
            .tan_half_fov = @tan(cam_fov_y * 0.5),
        };
    }
};

/// A camera move that speeds up along a smoothstep for the first `accel` of its time, cruises,
/// and slows down along a smoothstep over the last `brake` of it, so it starts and stops gently.
/// Each smoothstep covers half the distance a constant speed would.
const Ease = struct {
    accel: f32,
    brake: f32,

    /// Top speed as a multiple of the average speed.
    fn peak(self: Ease) f32 {
        return 1.0 / (1.0 - 0.5 * self.accel - 0.5 * self.brake);
    }

    /// Share of the way covered after `u` of the time.
    fn progress(self: Ease, u_raw: f32) f32 {
        const u = std.math.clamp(u_raw, 0.0, 1.0);
        const a = self.accel;
        const b = self.brake;
        const k = self.peak();
        if (u < a) return k * a * smoothstepIntegral(u / a);
        if (u <= 1.0 - b) return k * (0.5 * a + (u - a));
        return k * (0.5 * a + (1.0 - b - a) + b * (0.5 - smoothstepIntegral((1.0 - u) / b)));
    }

    /// Speed after `u` of the time as a multiple of the average speed: the slope of `progress`.
    fn speed(self: Ease, u: f32) f32 {
        if (u <= 0 or u >= 1) return 0;
        const k = self.peak();
        if (u < self.accel) return k * smoothstep01(u / self.accel);
        if (u <= 1.0 - self.brake) return k;
        return k * smoothstep01((1.0 - u) / self.brake);
    }
};

/// Integral of the smoothstep from 0 to x, for x in 0..1.
fn smoothstepIntegral(x: f32) f32 {
    return x * x * x - 0.5 * x * x * x * x;
}

/// How far the camera still is behind its resting point, in scene units.
fn introPull(intro: *const Intro) f32 {
    return switch (intro.phase) {
        .loading => intro_travel,
        .launch => intro_travel * (1.0 - intro_ease.progress(intro.elapsed / intro_seconds)),
        .settled => 0,
    };
}

/// Share of the still CPU water in the picture: all of it until the GPU takes over, then it
/// fades out as the flight starts.
fn introStill(intro: *const Intro) f32 {
    return switch (intro.phase) {
        .loading => 1,
        .launch => 1.0 - smoothstep01(intro.elapsed / intro_still_seconds),
        .settled => 0,
    };
}

/// Forward camera speed in scene units per second.
fn introSpeed(intro: *const Intro) f32 {
    if (intro.phase != .launch) return 0;
    return intro_travel / intro_seconds * intro_ease.speed(intro.elapsed / intro_seconds);
}

/// Size, relative to its size at rest, of something that rests `rest_dist` in front of the
/// camera while the camera is `pull` behind its resting point. It is drawn that much closer to
/// the centre of the view, too.
fn pullScale(rest_dist: f32, pull: f32) f32 {
    return rest_dist / @max(rest_dist + pull, 0.001);
}

/// Share of the contrast left after looking through `extra_dist` more units of water.
fn waterClarity(extra_dist: f32) f32 {
    return @exp(-@max(extra_dist, 0.0) / water_visibility);
}

/// Before the first frame a shark is moved back along its heading by most of the distance it
/// swims during the flight, so the sharks are spread through the view when the camera stops.
/// They swim from the first frame on, far away in the haze.
fn rewindForFlight(s: *Shark) void {
    const back = s.speed * intro_seconds * 0.8;
    s.x += @sin(s.yaw) * @cos(s.pitch) * back;
    s.y += @sin(s.pitch) * back;
}

fn spawnIntroParticle(ocean: *Ocean, p: *IntroParticle, d: f32) void {
    // Place the particle on its view ray at distance d, a little wider than the frustum so
    // the field has no visible edge.
    const half_h = d * @tan(cam_fov_y * 0.5);
    const aspect = ocean.width / @max(ocean.height, 1.0);
    p.* = .{
        .x = ocean.range(-1.15, 1.15) * half_h * aspect,
        .y = ocean.range(-1.15, 1.15) * half_h,
        .d = d,
        .r = ocean.range(0.018, 0.05),
        .alpha = ocean.range(0.25, 0.6),
        .drift_x = ocean.range(-0.10, 0.10),
        .drift_y = ocean.range(-0.14, 0.04),
    };
}

/// Moves the opening sequence forward by `dt` seconds. The flight starts once the renderer
/// reports that its backend has settled. Without the GPU there is no flight: the CPU path has
/// no 3D water or sharks to fly through, so the view starts at rest.
fn advanceIntro(ocean: *Ocean, dt: f32, backend_settled: bool, gpu_ready: bool) void {
    const intro = &ocean.intro;
    switch (intro.phase) {
        .loading => {
            if (!backend_settled) return;
            intro.* = .{ .phase = if (gpu_ready) .launch else .settled, .reveal_pending = true };
            motor.devtrace.mark("la intro deja de esperar: {s}.", .{if (gpu_ready) "empieza el vuelo con la GPU" else "sin GPU, la vista queda quieta"});
        },
        .launch => {
            intro.elapsed += dt;
            if (intro.elapsed >= intro_seconds) {
                intro.phase = .settled;
                return;
            }
            const speed = introSpeed(intro);
            for (&ocean.intro_particles) |*p| stepIntroParticle(ocean, p, speed, dt);
        },
        .settled => {
            for (&ocean.intro_particles) |*p| stepIntroParticle(ocean, p, 0, dt);
        },
    }
}

fn stepIntroParticle(ocean: *Ocean, p: *IntroParticle, speed: f32, dt: f32) void {
    p.d -= speed * dt;
    p.x += p.drift_x * dt;
    p.y += p.drift_y * dt;
    if (p.d < intro_particle_near) spawnIntroParticle(ocean, p, intro_particle_far - ocean.range(0, 2));
}

/// Marine snow drifting in front of the camera, for particles from `near` to `far` units away.
/// While the camera moves, each mote smears into the streak a camera shutter would record: it
/// points back toward the centre of the view and shrinks to a dot when the camera stops.
fn paintMarineSnow(rr: *gpu.Renderer, x: f32, y: f32, width: f32, height: f32, scale: f32, ocean: *const Ocean, near: f32, far: f32) void {
    const focal = height * 0.5 / @tan(cam_fov_y * 0.5);
    const cx = x + width * 0.5;
    const cy = y + height * 0.5;
    const speed = introSpeed(&ocean.intro);
    // The snow comes in with the live water.
    const live = 1.0 - introStill(&ocean.intro);
    for (&ocean.intro_particles) |*p| {
        if (p.d < near or p.d >= far) continue;
        const k = focal / p.d;
        const sx = cx + p.x * k;
        const sy = cy - p.y * k;
        // Particles fade in from the far distance and out as they pass the camera, so the
        // nearest ones do not appear as large opaque discs.
        const alpha = live * p.alpha * std.math.clamp((intro_particle_far - p.d) / 6.0, 0.0, 1.0) *
            std.math.clamp((p.d - intro_particle_near) / 2.5, 0.0, 1.0);
        if (alpha <= 0.01) continue;

        const thick = std.math.clamp(p.r * k * scale * 0.35, 0.6 * scale, 2.2 * scale);
        const dx = sx - cx;
        const dy = sy - cy;
        const from_center = @sqrt(dx * dx + dy * dy);
        // Screen distance the particle covers while the shutter is open.
        const len = @min(from_center * speed / p.d * intro_particle_exposure, 70.0 * scale);
        if (sx + len + thick < x or sx - len - thick > x + width or
            sy + len + thick < y or sy - len - thick > y + height) continue;

        const core = premul(.{ .r = 0.80, .g = 0.96, .b = 1.0, .a = alpha * 0.90 });
        if (len < 2.0 * scale) {
            // A settled particle is a single dot. Only streaks get a halo, which keeps the CPU path cheap.
            rr.ellipse(sx - thick * 1.25, sy - thick * 1.25, thick * 2.5, thick * 2.5, thick * 1.25, thick * 1.25, 0, core);
            continue;
        }
        const ux = if (from_center > 0.5) dx / from_center else 1;
        const uy = if (from_center > 0.5) dy / from_center else 0;
        // The streak runs from the head back toward the centre; its midpoint is drawn here.
        const mx = sx - ux * len * 0.5;
        const my = sy - uy * len * 0.5;
        const rx = len * 0.5 + thick;
        const angle = std.math.atan2(uy, ux);
        const glow = premul(.{ .r = 0.66, .g = 0.92, .b = 1.0, .a = alpha * 0.30 });
        rr.ellipse(mx - rx, my - thick * 2.0, rx * 2, thick * 4.0, rx, thick * 2.0, angle, glow);
        rr.ellipse(mx - rx, my - thick, rx * 2, thick * 2.0, rx, thick, angle, core);
    }
}

pub fn paint(self: *Ocean, rr: *gpu.Renderer, x: f32, y: f32, width: f32, height: f32, scale: f32, now_ns: i64) void {
    const dt = if (self.last_ns == 0) 0.016 else @min(@as(f32, @floatFromInt(now_ns - self.last_ns)) / @as(f32, std.time.ns_per_s), 0.05);
    self.last_ns = now_ns;
    self.resize(width, height);
    if (!self.took_launcher_sharks) {
        self.took_launcher_sharks = true;
        if (motor.window.launcher.sea_sharks) |where| self.takeLauncherSharks(where);
    }
    advanceIntro(self, dt, rr.backend_settled, rr.gpu_active);
    self.advancePan(dt, rr.gpu_active);
    self.update(dt);

    const pull = introPull(&self.intro);
    const view = View{ .x = x, .y = y, .w = width, .h = height, .pull = pull, .pan_px = self.pan.at * width };
    const paint_cam = PaintCamera.init(width, height, pull);
    // Screen-space layers (veils, broad light glows, plankton) belong to the water right around
    // the camera; they come in as the camera settles.
    const arrival = @exp(-pull / 1.5);

    // Layer 1: GPU underwater ocean shader (surface, light shafts, seafloor, caustics,
    // and physical 2D wave-equation optical refraction).
    const wave_img: ?*gpu.Image = if (self.water.active and self.water.img.w > 0) &self.water.img else null;
    const still = introStill(&self.intro);
    rr.oceanBackdrop(x, y, width, height, .{
        .time = self.time,
        .pull = pull,
        .pan = self.pan.at * panSpan(width, height),
        .still = still,
        .wave_img = wave_img,
    });

    // Layer 2: Kelp forest behind the sharks & distant fish school.
    paintKelpRange(rr, view, self.kelp[0..], false, self.time);
    paintSchoolAt(rr, view, &self.schools[0], self.time);

    // Layer 3: Zone 0 — Abyssal deep background plane (giant whale sharks & distant deep silhouettes).
    const drew_abyss = paintSharksRange(rr, x, y, width, height, self, &paint_cam, scale, 0, 3, true);

    // The loading frame is drawn on the CPU, where full-screen veils and rays cost tens of
    // milliseconds, so those layers wait for the GPU frames and come in with the live water.
    const water_layers = self.intro.phase != .loading;
    const live = 1.0 - still;

    // Layer 4: Deep pelagic atmospheric haze IN FRONT of Zone 0,
    // visually pushing all abyssal sharks meters deep into the open ocean.
    if (water_layers) paintDepthVeil(rr, x, y, width, height, 0.14 * live);

    // Layer 5: Zone 1 — Far-mid ocean sharks & mid reef life.
    paintPlanktonLayer(rr, x, y, self, false, arrival);
    const drew_mid = paintSharksRange(rr, x, y, width, height, self, &paint_cam, scale, 3, 5, !drew_abyss);
    paintSchoolAt(rr, view, &self.schools[1], self.time);

    // Layer 6: Subtle mid-water haze & sunbeam veil separating mid & foreground planes.
    if (water_layers) {
        paintDepthVeil(rr, x, y, width, height, 0.05 * live);
        paintWaterRays(rr, x, y, width, height, self.time, 0.036 * arrival);
    }

    // Layer 7: Zone 2 + Zone 3 — Crisp near-mid sharks & foreground mouse hero.
    _ = paintSharksRange(rr, x, y, width, height, self, &paint_cam, scale, 5, shark_count, !(drew_abyss or drew_mid));

    // Layer 8: Foreground water atmosphere IN FRONT of the sharks (delicate light
    // glints, drifting marine snow, foreground kelp blades).
    if (water_layers) paintWaterRays(rr, x, y, width, height, self.time + 1.4, 0.026 * arrival);
    paintPlanktonLayer(rr, x, y, self, true, arrival);
    paintKelpRange(rr, view, self.kelp[0..], true, self.time);

    // During the flight the snow nearer than the input is painted in front of it by `paintFront`.
    const snow_near = if (self.intro.phase == .settled) 0 else composer_rest_dist + pull;
    if (water_layers) paintMarineSnow(rr, x, y, width, height, scale, self, snow_near, std.math.inf(f32));
}

/// Paints what is nearer than the input during the opening flight: the kelp along the path
/// and the nearest marine snow. The app draws it over its UI; at rest it paints nothing.
pub fn paintFront(self: *const Ocean, rr: *gpu.Renderer, x: f32, y: f32, width: f32, height: f32, scale: f32) void {
    if (self.intro.phase == .settled) return;
    const pull = introPull(&self.intro);
    paintKelpRange(rr, .{ .x = x, .y = y, .w = width, .h = height, .pull = pull }, self.passby_kelp[0..], null, self.time);
    if (self.intro.phase == .launch) paintMarineSnow(rr, x, y, width, height, scale, self, 0, composer_rest_dist + pull);
}

/// Size of the input relative to its size at rest: it rests `composer_rest_dist` in front of
/// the camera, so it starts small and far away and arrives with the camera.
pub fn composerScale(self: *const Ocean) f32 {
    return pullScale(composer_rest_dist, introPull(&self.intro));
}

/// Covers an input drawn at `drawn_scale` of its resting size with the water between it and the
/// camera. The box is the input's drawn rectangle in pixels; `view_y` and `view_h` locate the
/// ocean on screen, to match the colour of the water behind it.
pub fn paintComposerHaze(rr: *gpu.Renderer, box_x: f32, box_y: f32, box_w: f32, box_h: f32, drawn_scale: f32, view_y: f32, view_h: f32) void {
    if (!(drawn_scale > 0 and drawn_scale < 1)) return;
    const extra_dist = composer_rest_dist * (1.0 / drawn_scale - 1.0);
    const haze = 1.0 - waterClarity(extra_dist);
    if (haze < 0.004) return;
    // The haze is a soft box a little larger than the input, so it also takes its shadow.
    const blur = box_h * 0.5 + 2.0;
    const water = waterColorAt((box_y + box_h * 0.5 - view_y) / @max(view_h, 1.0));
    rr.boxShadow(box_x - blur, box_y - blur, box_w + blur * 2, box_h + blur * 2, .{}, blur, premul(.{ .r = water.r, .g = water.g, .b = water.b, .a = haze }));
}

/// The water colour the backdrop shader shows at height `v` (0 = top, 1 = bottom of the view)
/// before light detail: `oceanDepthColor` plus the glow from the surface.
fn waterColorAt(v_raw: f32) Color {
    const v = std.math.clamp(v_raw, 0.0, 1.0);
    const top = [3]f32{ 0.056, 0.335, 0.525 };
    const mid = [3]f32{ 0.022, 0.155, 0.285 };
    const bot = [3]f32{ 0.008, 0.054, 0.120 };
    const glow = @exp(-v * 3.4);
    var c: [3]f32 = undefined;
    for (0..3) |i| {
        c[i] = if (v < 0.44) mix(top[i], mid[i], smoothstep01(v / 0.44)) else mix(mid[i], bot[i], smoothstep01((v - 0.44) / 0.56));
    }
    return .{ .r = c[0] + 0.040 * glow, .g = c[1] + 0.20 * glow, .b = c[2] + 0.30 * glow, .a = 1 };
}

/// Where the ocean is drawn and how far the camera is behind its resting point.
const View = struct {
    x: f32,
    y: f32,
    w: f32,
    h: f32,
    pull: f32,
    /// How far the camera has panned to the right, in px at the input's distance.
    pan_px: f32 = 0,

    fn centerX(v: View) f32 {
        return v.x + v.w * 0.5;
    }

    fn centerY(v: View) f32 {
        return v.y + v.h * 0.5;
    }

    /// Pixels per scene unit at distance 1.
    fn focal(v: View) f32 {
        return v.h * 0.5 / @tan(cam_fov_y * 0.5);
    }
};

/// Scene units per pixel at distance 1 in the 640 px high view the edge kelp was laid out for.
fn kelpRefUnitsPerPx() f32 {
    return @tan(cam_fov_y * 0.5) / 320.0;
}

fn kelpFartherFirst(_: void, a: Kelp, b: Kelp) bool {
    return a.dist > b.dist;
}

fn paintDepthVeil(rr: *gpu.Renderer, x: f32, y: f32, width: f32, height: f32, alpha: f32) void {
    // Subtle vertical ocean-water veil sandwiched between the abyssal whale shark
    // and mid-water sharks to reinforce genuine underwater atmospheric perspective.
    const top = premul(rgbaA(0x0B4B75, alpha * 0.90));
    const bot = premul(rgbaA(0x03182E, alpha * 1.15));
    rr.linearGradient(x, y, width, height, .{}, top, bot, std.math.pi * 0.5);
}

fn paintWaterRays(rr: *gpu.Renderer, x: f32, y: f32, width: f32, height: f32, time: f32, strength: f32) void {
    // Subtle translucent volumetric shafts layered between and in front of the
    // 3D sharks so they visibly glide through beams of underwater light.
    const rays = [_]struct { ratio: f32, rx: f32, ry: f32, tilt: f32, phase: f32 }{
        .{ .ratio = 0.22, .rx = 115, .ry = height * 0.56, .tilt = -0.14, .phase = 0.4 },
        .{ .ratio = 0.54, .rx = 130, .ry = height * 0.60, .tilt = 0.06, .phase = 2.3 },
        .{ .ratio = 0.82, .rx = 105, .ry = height * 0.52, .tilt = 0.18, .phase = 4.1 },
    };
    for (rays) |ray| {
        const sway = @sin(time * 0.45 + ray.phase) * 18;
        const pulse = 0.82 + 0.18 * @sin(time * 0.8 + ray.phase * 1.7);
        const cx = x + width * ray.ratio + sway;
        const cy = y + height * 0.26;
        const c = @cos(ray.tilt);
        const s = @sin(ray.tilt);
        const ex = @sqrt(ray.rx * ray.rx * c * c + ray.ry * ray.ry * s * s);
        const ey = @sqrt(ray.rx * ray.rx * s * s + ray.ry * ray.ry * c * c);
        rr.radialGradientEx(
            cx - ex,
            cy - ey,
            ex * 2,
            ey * 2,
            .{},
            premul(rgbaA(0x7DD3FC, strength * pulse)),
            .{ .r = 0, .g = 0, .b = 0, .a = 0 },
            0,
            0,
            ray.rx,
            ray.ry,
            ray.tilt,
        );
    }
}

/// Kelp nearer than this to the camera has passed it.
const kelp_near_clip: f32 = 0.35;
/// Kelp up to this far away is seen clearly; beyond, it fades into the water.
const kelp_clear_dist: f32 = 12.0;

/// Paints the stalks of `kelp` (sorted far to near) through the camera of `view`. With
/// `front` set, only the stalks of that layer: the nearest ones are drawn after the sharks.
/// Screen x of the root of a stalk `dist` in front of the camera. As the camera pans the stalk
/// slides by at its distance. The forest repeats every `period`, half as wide again as the view,
/// so the stalks that slide out of one side come back in on the other, and at rest every stalk
/// stands where `side` puts it.
fn kelpRootX(view: View, side: f32, dist: f32) f32 {
    const from_center = side * view.w * 0.5 / dist - view.pan_px * composer_rest_dist / dist;
    const period = view.w * composer_rest_dist / dist * @ceil(1.5 * dist / composer_rest_dist);
    return view.centerX() + from_center - period * @round(from_center / period);
}

fn paintKelpRange(rr: *gpu.Renderer, view: View, kelp: []const Kelp, front: ?bool, time: f32) void {
    const focal = view.focal();
    for (kelp) |*k| {
        if (front) |want| {
            if (k.front != want) continue;
        }
        const dist = k.dist + view.pull;
        if (dist < kelp_near_clip) continue;
        // Stalks at rest keep their layer's look; the nearest are dark silhouettes.
        const layer_alpha_base: f32 = if (front) |f| (if (f) @as(f32, 1.25) else 0.85) else 1.0;
        const layer_alpha = k.alpha * layer_alpha_base * waterClarity(dist - kelp_clear_dist);
        if (layer_alpha < 0.01) continue;
        const tint: u32 = if (front == true) 0x05223B else k.tint_hex;

        const unit_px = focal / dist;
        const bx = kelpRootX(view, k.side, dist);
        const by = view.centerY() + ocean_floor_depth * unit_px;
        const stalk_h = k.height * unit_px;
        const width_px = k.width * unit_px;
        const sway_px = k.sway * unit_px;
        // Skip a stalk wholly beside or below the view; leaves and sway reach a little past the stem.
        const reach = sway_px + width_px * 4.0 + stalk_h * 0.12;
        if (bx + reach < view.x or bx - reach > view.x + view.w) continue;
        if (by - stalk_h - reach > view.y + view.h) continue;

        // About one segment per 22 px of stalk: far stalks need few.
        const segments: usize = @intFromFloat(std.math.clamp(@round(stalk_h / 22.0), 5.0, 14.0));
        const inv_seg: f32 = 1.0 / @as(f32, @floatFromInt(segments));
        const seg_h = stalk_h * inv_seg;
        const bottom = view.y + view.h;

        var i: usize = 0;
        while (i < segments) : (i += 1) {
            const t0 = @as(f32, @floatFromInt(i)) * inv_seg;
            const t1 = @as(f32, @floatFromInt(i + 1)) * inv_seg;
            const y0 = by - stalk_h * t0;
            const y1 = by - stalk_h * t1;
            // Segments still below the view: the stalk rises from the seafloor out of sight.
            if (y1 - seg_h > bottom) continue;
            const off0 = @sin(time * k.speed + k.phase - t0 * 2.1) * (0.78 * t0 * t0 + 0.22 * t0) * sway_px;
            const off1 = @sin(time * k.speed + k.phase - t1 * 2.1) * (0.78 * t1 * t1 + 0.22 * t1) * sway_px;
            const x0 = bx + off0;
            const x1 = bx + off1;
            const cx = (x0 + x1) * 0.5;
            const cy = (y0 + y1) * 0.5;
            const dx = x1 - x0;
            const dy = y1 - y0;
            const seg_len = @sqrt(dx * dx + dy * dy);
            const stem_ang = std.math.atan2(dy, dx);
            const stem_w = @max(@min(2.0, 0.8 + width_px * 0.12), width_px * 0.24 * (1.0 - t0 * 0.55));
            const stem_col = premul(rgbaA(tint, layer_alpha * (0.65 + 0.35 * t0)));

            rr.ellipse(cx - seg_len * 0.56, cy - stem_w, seg_len * 1.12, stem_w * 2, seg_len * 0.56, stem_w, stem_ang, stem_col);
            // A thin, paler stripe along the sunlit side of the stem gives each blade some volume.
            // Thin far stems are too narrow to show it.
            if (stem_w >= 1.5) {
                const hl_x = cx - @sin(stem_ang) * stem_w * 0.35;
                const hl_y = cy + @cos(stem_ang) * stem_w * 0.35;
                const hl_col = premul(rgbaA(0x2E8FB8, layer_alpha * (0.22 + 0.18 * t0)));
                rr.ellipse(hl_x - seg_len * 0.46, hl_y - stem_w * 0.22, seg_len * 0.92, stem_w * 0.44, seg_len * 0.46, stem_w * 0.22, stem_ang, hl_col);
            }

            if (i >= 1) {
                const side: f32 = if ((i & 1) == 0) 1.0 else -1.0;
                const taper = 1.0 - t0 * 0.48;
                const leaf_len = (seg_h * 0.55 + width_px * 1.35) * taper;
                const leaf_w = width_px * 0.38 * taper;
                const leaf_ang = stem_ang + side * (0.58 + 0.14 * @sin(time * k.speed * 1.3 + k.phase + t0 * 3.0));
                const lx = cx + @cos(leaf_ang) * (leaf_len * 0.65);
                const ly = cy + @sin(leaf_ang) * (leaf_len * 0.65);
                const leaf_col = premul(rgbaA(tint, layer_alpha * (0.55 + 0.40 * t0)));
                rr.ellipse(lx - leaf_len, ly - leaf_w, leaf_len * 2, leaf_w * 2, leaf_len, leaf_w, leaf_ang, leaf_col);
            }
        }
    }
}

fn paintPlanktonLayer(rr: *gpu.Renderer, x: f32, y: f32, ocean: *Ocean, foreground: bool, fade: f32) void {
    if (fade < 0.01) return;
    for (&ocean.plankton, 0..) |*p, pi| {
        const is_front = (pi % 3) == 0;
        if (is_front != foreground) continue;
        const alpha = fade * if (foreground) p.alpha * 1.15 else p.alpha * 0.72;
        const col = premul(rgbaA(0xBAE6FD, alpha));
        const d = p.r * 2;
        // A soft halo around each mote, so it reads as light in water rather than a flat dot.
        const halo = p.r * 2.4;
        const halo_col = premul(rgbaA(0xBAE6FD, alpha * 0.20));
        rr.linearGradient(x + p.x - halo, y + p.y - halo, halo * 2, halo * 2, .{ .tl = halo, .tr = halo, .br = halo, .bl = halo }, halo_col, halo_col, 0);
        rr.linearGradient(x + p.x - p.r, y + p.y - p.r, d, d, .{ .tl = p.r, .tr = p.r, .br = p.r, .bl = p.r }, col, col, 0);
    }
}

/// Paints a school at its distance in front of the resting camera.
fn paintSchoolAt(rr: *gpu.Renderer, view: View, school: *const School, time: f32) void {
    const alpha = school.color.a * waterClarity(view.pull);
    if (alpha < 0.01) return;
    const k = pullScale(school.rest_dist, view.pull);
    const col = premul(.{ .r = school.color.r, .g = school.color.g, .b = school.color.b, .a = alpha });
    const belly = premul(.{ .r = 0.80, .g = 0.95, .b = 1.0, .a = alpha * 0.6 });
    const fin = premul(.{ .r = school.color.r * 0.55, .g = school.color.g * 0.60, .b = school.color.b * 0.65, .a = alpha });
    for (&school.fish) |*fish| {
        var f = fish.*;
        f.size *= k;
        const ang = std.math.atan2(f.vy, f.vx);
        const cx = view.centerX() + (f.x - view.w * 0.5) * k;
        const cy = view.centerY() + (f.y - view.h * 0.5) * k;
        const half_len = f.size * 1.75;
        const half_h = f.size * 0.56;
        const perp_x = -@sin(ang);
        const perp_y = @cos(ang);
        // The tail beats about its hinge at the rear of the body, out of step with the school.
        const hinge_x = cx - @cos(ang) * half_len;
        const hinge_y = cy - @sin(ang) * half_len;
        const tail_ang = ang + 0.45 * @sin(time * (5.5 + f.size * 0.5) + f.phase);
        const tail_len = f.size * 0.95;
        const tail_cx = hinge_x - @cos(tail_ang) * tail_len;
        const tail_cy = hinge_y - @sin(tail_ang) * tail_len;
        rr.ellipse(tail_cx - tail_len, tail_cy - f.size * 0.42, tail_len * 2, f.size * 0.84, tail_len, f.size * 0.42, tail_ang, col);
        rr.ellipse(cx - half_len, cy - half_h, half_len * 2, half_h * 2, half_len, half_h, ang, col);
        // Paler belly on the lower side and a darker dorsal fin on the upper side.
        const belly_x = cx + perp_x * half_h * 0.38;
        const belly_y = cy + perp_y * half_h * 0.38;
        rr.ellipse(belly_x - half_len * 0.8, belly_y - half_h * 0.4, half_len * 1.6, half_h * 0.8, half_len * 0.8, half_h * 0.4, ang, belly);
        const fin_x = cx - perp_x * half_h * 0.92;
        const fin_y = cy - perp_y * half_h * 0.92;
        rr.ellipse(fin_x - f.size * 0.45, fin_y - f.size * 0.16, f.size * 0.9, f.size * 0.32, f.size * 0.45, f.size * 0.16, ang, fin);
    }
}

fn selectSharkModel(ocean: *Ocean, kind: ModelKind) ?*SharkModel {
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

fn sampleSharkBones(sm: *SharkModel, s: *const Shark, out: [][16]f32) usize {
    const count = sampleSharkClips(sm, s, out);
    if (sm.jaw) |jaw| {
        // The clips keep the jaw closed, so the gape is posed here: the jaw hinges about its own
        // X axis, carried by the head's posed global.
        const posed = sm.model.globals[jaw.head_node].mul(jaw.rest).mul(model3d.Mat4.rotateX(-s.mouth)).mul(jaw.inv_bind);
        out[jaw.skin] = posed.m;
    }
    return count;
}

fn sampleSharkClips(sm: *SharkModel, s: *const Shark, out: [][16]f32) usize {
    if (!sm.has_multi_clips) {
        return sm.model.sampleBones(s.stroke_phase, out);
    }

    // All clips share one continuous `stroke_phase` (measured in full tail beats):
    // Swim = 2 beats/loop, SwimFast = 2 beats/loop, TurnLeft/Right = 3 beats/loop,
    // IdleFloat = 1 beat/loop -> 100% phase-locked, ZERO loop discontinuities!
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

/// Whether an active shark is in view, margins included, with the camera `pull` units behind
/// its resting point: farther back, the view takes in more of the water around the resting frame.
fn sharkVisible(s: *const Shark, width: f32, height: f32, pull: f32) bool {
    if (s.life != .active) return false;
    const m = sharkMargins(isGiant(s.model_kind));
    const k = pullScale(cam_z - s.depth_z, pull);
    const px = width * 0.5 + (s.x - width * 0.5) * k;
    const py = height * 0.5 + (s.y - height * 0.5) * k;
    return px >= -m.x * k and px <= width + m.x * k and py >= -m.y * k and py <= height + m.y * k;
}

/// Where the mesh of shark `s` stands and how it is posed for the camera `cam`. Its far
/// silhouette is placed with the same transform.
fn sharkModelMatrix(s: *const Shark, cam: *const PaintCamera, width: f32, height: f32) model3d.Mat4 {
    const dist = cam_z - s.depth_z;
    const vis_half_h = dist * cam.tan_half_fov;
    const vis_half_w = vis_half_h * cam.aspect;
    const nx = (s.x / width) * 2.0 - 1.0;
    const ny = 1.0 - (s.y / height) * 2.0;
    const wx = nx * vis_half_w;
    const wy = ny * vis_half_h;

    const ray_pitch = std.math.atan2(wy, dist);
    const is_giant = isGiant(s.model_kind);
    // Keep the beloved 3/4 hero tilt on the mouse-following shark,
    // while giving whale sharks a true level horizontal profile (no nose-down look!)
    // and roaming sharks a balanced natural underwater side-3/4 angle.
    const elev_base: f32 = if (is_giant) 0.10 else if (s.follows_mouse) hero_elev_rad else 0.22;
    const ray_pitch_scale: f32 = if (is_giant) 0.35 else if (s.follows_mouse) 1.0 else 0.68;
    const elev_m = model3d.Mat4.rotateX(elev_base * @cos(s.pitch) + ray_pitch * ray_pitch_scale);
    const ray_yaw = std.math.atan2(wx, dist);

    const scale_m = model3d.Mat4.scaleUniform(s.size);
    // Sharks roll a little into their turns; the chaser leans in hard, so its swoops look eager.
    const lean: f32 = if (is_giant) 0.08 else mix(0.12, chase_lean, s.follow_mix);
    const rot_z = model3d.Mat4.rotateZ(s.bank * lean);
    const rot_x = model3d.Mat4.rotateX(s.pitch);
    const rot_y = model3d.Mat4.rotateY(s.yaw - ray_yaw * (if (is_giant) @as(f32, 0.14) else 0.25));
    const trans = model3d.Mat4.translate(.{ .x = wx, .y = wy, .z = s.depth_z });
    const local_orient = model3d.Mat4.mul(rot_y, model3d.Mat4.mul(rot_x, model3d.Mat4.mul(rot_z, scale_m)));
    return model3d.Mat4.mul(trans, model3d.Mat4.mul(elev_m, local_orient));
}

/// Fog the shark mesh is drawn with: its own haze at rest, plus the water still between the
/// camera and its resting point, of which `clarity` of the contrast gets through.
fn sharkLiveFog(s: *const Shark, clarity: f32) f32 {
    const rest_fog = std.math.clamp(s.fog_amount - s.dz * 0.032, 0.01, 0.78);
    return 1.0 - (1.0 - rest_fog) * clarity;
}

/// Share of the water colour in a shark pixel drawn with fog `fog`, as the mesh shader blends
/// it (`psMesh`, water on).
fn meshFogBlend(fog: f32) f32 {
    return std.math.clamp(fog * 1.15 + 0.08, 0.0, 1.0);
}

/// A far shark as the water shows it. The haze hides all its shading, so the mesh shader paints
/// it in the colour of the water behind it and it reads as a shadow against the light. This is
/// that shape: the silhouette of the mesh, posed with the mesh transform (shark_outline.zig,
/// which the launcher's first frame draws its sharks with too). It is drawn as an image of the
/// pixels it covers, so the CPU frames and the first GPU frames show exactly the same shark.
fn paintSharkSilhouette(rr: *gpu.Renderer, view: View, ocean: *Ocean, slot: usize, s: *const Shark, alpha: f32) void {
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
    // Whole pixels of the window, inside the view.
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
    // The shader takes the water colour at each pixel's row; a far shark spans few rows.
    const water = shark_outline.waterColorAt(sil.mid_v);
    const sink = SilhouetteSink{ .si = si, .x0 = box.x0, .y0 = box.y0, .color = .{ water[0] * alpha, water[1] * alpha, water[2] * alpha, alpha } };
    var scratch: [1024]f32 = undefined;
    shark_outline.cover(&sil, view.x, view.y, box, &scratch, &sink);
    si.serial +%= 1;
    si.img.id = silhouette_image_id | (@as(u64, slot) << 32) | si.serial;
    rr.drawImage(@floatFromInt(box.x0), @floatFromInt(box.y0), @floatFromInt(si.img.w), @floatFromInt(si.img.h), &si.img);
}

/// Image ids of the silhouettes ("SH" in the top bytes), apart from every other image's.
const silhouette_image_id: u64 = 0x5348 << 48;

/// A slot's silhouette as an image, rewritten every frame it shows, in a buffer that only grows
/// (with room to spare, so a shark coming closer does not reallocate it every frame). The
/// renderer keys the GPU texture on this image, so its size changes only when the buffer grows.
const SilhouetteImage = struct {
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

    fn deinit(si: *SilhouetteImage, a: std.mem.Allocator) void {
        if (si.buf.len != 0) a.free(si.buf);
        si.* = .{};
    }
};

/// Writes a silhouette's coverage into its image as premultiplied BGRA, the pixels the
/// launcher blends into its own frame (shark_outline.shade).
const SilhouetteSink = struct {
    si: *SilhouetteImage,
    x0: i32,
    y0: i32,
    /// Premultiplied.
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

/// Frees the silhouettes once the meshes have taken over from them.
fn releaseSilhouettes(ocean: *Ocean) void {
    var any = false;
    for (&ocean.silhouettes) |*si| {
        if (si.buf.len != 0) {
            si.deinit(ocean.a);
            any = true;
        }
    }
    if (any) motor.devtrace.mark("las siluetas se fueron: solo quedan los tiburones 3D.", .{});
}

/// Where the camera `cam` shows scene point `p` in `view`: pixel position, distance ahead of
/// the camera, and pixels per scene unit at that distance. Null behind the near plane.
fn projectPoint(view: View, cam: *const PaintCamera, p: model3d.Vec3) ?struct { x: f32, y: f32, d: f32, k: f32 } {
    const d = cam.cam_eye.z - p.z;
    if (d < 0.5) return null;
    const k = view.focal() / d;
    return .{ .x = view.centerX() + p.x * k, .y = view.centerY() - p.y * k, .d = d, .k = k };
}

fn releaseUploadedCpuAssets(ocean: *Ocean) void {
    // Release CPU-side geometry & texture copies ONLY after DX11 confirms VRAM upload.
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

fn paintSharksRange(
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

    const pull = introPull(&ocean.intro);
    const view = View{ .x = x, .y = y, .w = width, .h = height, .pull = pull };
    // The CPU frames before the GPU takes over show the far sharks as silhouettes; the first GPU
    // frames fade from them to the meshes, as the still water fades into the live water.
    const still = introStill(&ocean.intro);
    const outline_k = @min(1.0, 2.0 * still);
    const mesh_k = @min(1.0, 2.0 * (1.0 - still));
    if (!rr.gpu_active and ocean.intro.phase == .loading) {
        for (ocean.sharks[start_idx..end], start_idx..) |*s, slot| {
            if (sharkVisible(s, width, height, pull)) paintSharkSilhouette(rr, view, ocean, slot, s, s.depth_alpha);
        }
        return false;
    }

    // On Direct3D 11, render every visible shark directly on the GPU with full
    // 27-bone blended animations, live underwater caustics and depth-matched fog.
    if (rr.gpu_active) {
        // Water between the camera and where the shark will be at rest hides it while far away.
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
                paintSharkSilhouette(rr, view, ocean, start_idx + idx, s, s.depth_alpha * outline_k);
            }
        } else {
            releaseSilhouettes(ocean);
        }
        if (mesh_k <= 0) return false;

        // Subtle floating underwater shadows directly beneath each visible shark.
        for (ocean.sharks[start_idx..end], 0..) |*s, idx| {
            if ((vis_mask & (@as(u16, 1) << @intCast(idx))) == 0) continue;
            const dist = cam_z - s.depth_z;
            const k = pullScale(dist, pull);
            const persp_scale = (cam_z / dist) * s.size * k;
            const sh_rx = 72.0 * persp_scale * scale;
            const sh_ry = 22.0 * persp_scale * scale;
            const sx = x + width * 0.5 + (s.x - width * 0.5) * k + 6.0 * scale * k;
            const sy = y + height * 0.5 + (s.y - height * 0.5) * k + 38.0 * persp_scale * scale;
            const sh_alpha = 0.22 * (1.0 - s.fog_amount * 0.65) * s.depth_alpha * clarity;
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
                .alpha = s.depth_alpha * mesh_k,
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

    // While DX11 is still initializing on the first frame, skip CPU software
    // rasterization so startup stays instant and never allocates CPU 3D scratch.
    if (rr.be_info.driver.len == 0 or start_idx > 0) return false;

    // CPU-only fallback (machines without Direct3D 11): preview_34 angle.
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

// ---------------------------------------------------------------------------
// Cinematic 3D Whale-Shark Screen Transition Overlay (Enter on input)
// ---------------------------------------------------------------------------

const TransitionPose = struct {
    pos: model3d.Vec3,
    yaw: f32,
    pitch: f32,
    bank: f32,
    yaw_rate: f32,
    pitch_rate: f32,
};

fn smoothstep01(x: f32) f32 {
    const t = std.math.clamp(x, 0.0, 1.0);
    return t * t * (3.0 - 2.0 * t);
}

fn catmullRom3(p0: model3d.Vec3, p1: model3d.Vec3, p2: model3d.Vec3, p3: model3d.Vec3, t: f32) model3d.Vec3 {
    const t2 = t * t;
    const t3 = t2 * t;
    return .{
        .x = 0.5 * ((2.0 * p1.x) + (-p0.x + p2.x) * t + (2.0 * p0.x - 5.0 * p1.x + 4.0 * p2.x - p3.x) * t2 + (-p0.x + 3.0 * p1.x - 3.0 * p2.x + p3.x) * t3),
        .y = 0.5 * ((2.0 * p1.y) + (-p0.y + p2.y) * t + (2.0 * p0.y - 5.0 * p1.y + 4.0 * p2.y - p3.y) * t2 + (-p0.y + 3.0 * p1.y - 3.0 * p2.y + p3.y) * t3),
        .z = 0.5 * ((2.0 * p1.z) + (-p0.z + p2.z) * t + (2.0 * p0.z - 5.0 * p1.z + 4.0 * p2.z - p3.z) * t2 + (-p0.z + 3.0 * p1.z - 3.0 * p2.z + p3.z) * t3),
    };
}

/// Evaluates ONE continuous C2 3D world-space Catmull-Rom swimming spline:
/// enters slowly from the deep left horizon -> arcs forward over the input card
/// -> banks gracefully right across center screen -> glides smoothly out right.
fn evalSplinePoint(s_raw: f32) model3d.Vec3 {
    const pts = [_]model3d.Vec3{
        .{ .x = -24.5, .y = 2.4, .z = -12.0 }, // P0 phantom approach
        .{ .x = -17.5, .y = 1.6, .z = -9.0 }, //  P1 s=0.00 (off-screen deep left)
        .{ .x = -9.0, .y = 0.65, .z = -3.4 }, //  P2 s=0.20 (emerging calmly from left)
        .{ .x = -2.4, .y = -0.28, .z = 5.4 }, //  P3 s=0.40 (hero pass right over the input!)
        .{ .x = 0.20, .y = -0.05, .z = 10.9 }, // P4 s=0.60 (ultra-close broadside, strictly outside camera!)
        .{ .x = 5.8, .y = 0.06, .z = 8.4 }, //    P5 s=0.80 (sweeping powerfully right)
        .{ .x = 17.5, .y = 0.35, .z = 4.6 }, //   P6 s=1.00 (tail cleanly cleared off right)
        .{ .x = 26.0, .y = 0.50, .z = 2.0 }, //   P7 phantom exit
    };
    const seg_count: f32 = 5.0; // P1..P6
    const s = std.math.clamp(s_raw, 0.0, 1.0) * seg_count;
    const idx_f = @min(@floor(s), seg_count - 1.0);
    const idx: usize = @intFromFloat(idx_f);
    const local_t = s - idx_f;
    return catmullRom3(pts[idx], pts[idx + 1], pts[idx + 2], pts[idx + 3], local_t);
}

fn evalHeadingAt(s: f32) struct { yaw: f32, pitch: f32 } {
    const eps: f32 = 0.004;
    const a = evalSplinePoint(@max(s - eps, 0.0));
    const b = evalSplinePoint(@min(s + eps, 1.0));
    const dx = b.x - a.x;
    const dy = b.y - a.y;
    const dz = b.z - a.z;
    const len = @max(@sqrt(dx * dx + dy * dy + dz * dz), 0.0001);
    const tx = dx / len;
    const ty = dy / len;
    const tz = dz / len;
    // Exact inverse of rotateY(yaw) * rotateX(pitch) * (0, 0, -1):
    // forward = (-sin(yaw)*cos(pitch), +sin(pitch), -cos(yaw)*cos(pitch)).
    return .{
        .yaw = std.math.atan2(-tx, -tz),
        .pitch = std.math.asin(std.math.clamp(ty, -0.70, 0.70)),
    };
}

fn evalTransitionPose(u_raw: f32, duration: f32) TransitionPose {
    const u = std.math.clamp(u_raw, 0.0, 1.0);
    // Single silky continuous progress curve: steady calm entry, fluid momentum
    // through the sweeping turn, graceful exit — ZERO stop-start keyframes!
    const s = 0.24 * u + 0.76 * smoothstep01(u);
    const pos = evalSplinePoint(s);
    const cur = evalHeadingAt(s);

    const eps: f32 = 0.012;
    const h_prev = evalHeadingAt(@max(s - eps, 0.0));
    const h_next = evalHeadingAt(@min(s + eps, 1.0));
    const ds = (@min(s + eps, 1.0) - @max(s - eps, 0.0)) * @max(duration, 0.5);
    const yaw_rate = normalizeAngle(h_next.yaw - h_prev.yaw) / @max(ds, 0.001);
    const pitch_rate = (h_next.pitch - h_prev.pitch) / @max(ds, 0.001);

    // Authentic natural roll INTO the turn (left turn yaw_rate > 0 -> bank < 0).
    const bank = std.math.clamp(-yaw_rate * 0.34, -0.44, 0.44);
    return .{
        .pos = pos,
        .yaw = cur.yaw,
        .pitch = cur.pitch,
        .bank = bank,
        .yaw_rate = yaw_rate,
        .pitch_rate = pitch_rate,
    };
}

/// What the top overlay reports to the host UI.
pub const TransitionEvent = struct {
    /// Neither the whale-shark pass nor a camera pan is running any more.
    finished: bool = false,
};

/// Paints the topmost layer over the UI: the camera-pan swipe and the cinematic 3D whale-shark
/// pass after Enter.
pub fn paintTransitionOverlay(
    self: *Ocean,
    rr: *gpu.Renderer,
    x: f32,
    y: f32,
    width: f32,
    height: f32,
    scale: f32,
    now_ns: i64,
) TransitionEvent {
    if (width <= 0 or height <= 0) return .{};
    // The picture smears under the whale: the camera follows it, so it stays sharp while the
    // water and the panels rush by. The light of the swipe crosses over everything.
    const swipe = panSwipeNow(self, width);
    if (swipe) |s| rr.panSwipe(x, y, width, height, s.blur, s.strength, s.progress, s.time);
    if (self.transition.active) paintWhalePass(self, rr, x, y, width, height, scale, now_ns);
    if (swipe) |s| rr.panSwipeLight(x, y, width, height, s.blur, s.strength, s.progress, s.time);
    return .{ .finished = !self.transition.active and !self.pan.moving };
}

/// The whale shark sweeping past the camera after Enter, with its shadow on the input, the mist
/// it stirs up and the motes off its fins.
fn paintWhalePass(self: *Ocean, rr: *gpu.Renderer, x: f32, y: f32, width: f32, height: f32, scale: f32, now_ns: i64) void {
    const tr = &self.transition;
    const dt = if (tr.last_ns == 0)
        0.016
    else
        @min(@max(@as(f32, @floatFromInt(now_ns - tr.last_ns)) / @as(f32, std.time.ns_per_s), 0.0), 0.04);
    tr.last_ns = now_ns;
    tr.elapsed += dt;
    self.time += dt * 0.25;

    const u = std.math.clamp(tr.elapsed / tr.duration, 0.0, 1.0);

    const pose = evalTransitionPose(u, tr.duration);
    const aspect = width / height;
    const tan_half_fov = @tan(cam_fov_y * 0.5);
    const dist = @max(cam_z - pose.pos.z, 3.0);
    const vis_half_h = dist * tan_half_fov;
    const vis_half_w = vis_half_h * aspect;
    // The camera pans after the whale: it is seen from where the camera is now.
    const cam_x = self.pan.at * panSpan(width, height);
    const sx_px = (0.5 + 0.5 * ((pose.pos.x - cam_x) / vis_half_w)) * width;
    const sy_px = (0.5 - 0.5 * (pose.pos.y / vis_half_h)) * height;

    // Graceful, weighty rhythmic tail sweeps powering smoothly through the turn.
    const power = 1.0 + 0.35 * @sin(u * std.math.pi);
    tr.stroke_phase += dt * (0.72 * power);

    // Emit delicate sparkling slipstream motes off the whale's sweeping wings.
    if (u > 0.14 and u < 0.88) {
        tr.mote_acc += dt * 58.0;
        while (tr.mote_acc >= 1.0) : (tr.mote_acc -= 1.0) {
            if (tr.mote_count < transition_mote_capacity) {
                const spread_x = self.range(-180.0, 140.0) * scale;
                const spread_y = self.range(-110.0, 110.0) * scale;
                tr.motes[tr.mote_count] = .{
                    .x = sx_px + spread_x,
                    .y = sy_px + spread_y,
                    .vx = self.range(-48.0, -10.0),
                    .vy = self.range(-38.0, 12.0),
                    .r = self.range(0.9, 2.2) * scale,
                    .age = 0,
                    .max_age = self.range(0.55, 1.10),
                };
                tr.mote_count += 1;
            }
        }
    }
    var mi: usize = 0;
    while (mi < tr.mote_count) {
        const m = &tr.motes[mi];
        m.age += dt;
        m.x += m.vx * dt;
        m.y += m.vy * dt;
        if (m.age >= m.max_age) {
            tr.mote_count -= 1;
            if (mi != tr.mote_count) tr.motes[mi] = tr.motes[tr.mote_count];
            continue;
        }
        mi += 1;
    }

    // 1. Soft moving underwater shadow cast onto the input card below as it glides over.
    if (u > 0.16 and u < 0.58) {
        const sh_fade = smoothstep01((u - 0.16) / 0.14) * (1.0 - smoothstep01((u - 0.44) / 0.14));
        if (sh_fade > 0.01) {
            const persp = cam_z / dist;
            const sh_rx = (165.0 * persp) * scale;
            const sh_ry = (56.0 * persp) * scale;
            const scx = x + sx_px + 16.0 * scale;
            const scy = y + sy_px + 48.0 * persp * scale;
            rr.radialGradientEx(
                scx - sh_rx,
                scy - sh_ry,
                sh_rx * 2.0,
                sh_ry * 2.0,
                .{},
                premul(rgbaA(0x010914, 0.32 * sh_fade)),
                .{ .r = 0, .g = 0, .b = 0, .a = 0 },
                0,
                0,
                sh_rx,
                sh_ry,
                -0.08,
            );
        }
    }

    // 2. Hardware 3D 27-bone Whale Shark at ONE consistent physical scale (2.25):
    // clamped strictly outside the camera near-plane so no fin or flank ever clips inside!
    if (rr.gpu_active) {
        if (selectSharkModel(self, .whale)) |sm| {
            if (sm.model.ensureGpuMesh()) |gpu_mesh| {
                const cam_eye = model3d.Vec3{ .x = cam_x, .y = 0, .z = cam_z };
                const view = model3d.Mat4.lookAt(cam_eye, .{ .x = cam_x, .y = 0, .z = 0 }, .{ .x = 0, .y = 1, .z = 0 });
                const proj = model3d.Mat4.perspectiveDx11(cam_fov_y, aspect, 0.12, 60.0);
                const view_proj = model3d.Mat4.mul(proj, view);

                const physical_scale: f32 = 2.25;
                // Max wing half-span is ~1.95 * scale -> guarantee >= 0.30 clearance from eye.
                const max_safe_z = cam_z - physical_scale * 2.02 - 0.30;
                const safe_pos = model3d.Vec3{
                    .x = pose.pos.x,
                    .y = pose.pos.y,
                    .z = @min(pose.pos.z, max_safe_z),
                };
                const scale_m = model3d.Mat4.scaleUniform(physical_scale);
                const rot_z = model3d.Mat4.rotateZ(pose.bank);
                const rot_x = model3d.Mat4.rotateX(pose.pitch);
                const rot_y = model3d.Mat4.rotateY(pose.yaw);
                const trans = model3d.Mat4.translate(safe_pos);
                const local_orient = model3d.Mat4.mul(rot_y, model3d.Mat4.mul(rot_x, model3d.Mat4.mul(rot_z, scale_m)));
                const model_mat = model3d.Mat4.mul(trans, local_orient);

                // Drive 27-bone TurnLeft/TurnRight + real-time C-curve spine flex
                // directly from the spline's continuous curvature!
                const turn_norm = std.math.clamp(pose.yaw_rate * 0.90, -1.0, 1.0);
                var proxy = Shark{
                    .species = .whale_shark,
                    .model_kind = .whale,
                    .stroke_phase = tr.stroke_phase,
                    .turn_blend = turn_norm,
                    .spine_bend = turn_norm * 0.56 + @sin(tr.stroke_phase * std.math.tau) * 0.08,
                    .spine_pitch = std.math.clamp(pose.pitch_rate * 0.45, -0.35, 0.35),
                    .fast_blend = 0.28 * @sin(u * std.math.pi),
                    .idle_blend = 0.0,
                };
                var bones: [gpu.max_mesh_bones][16]f32 = undefined;
                const bone_count = sampleSharkBones(sm, &proxy, &bones);

                // Real physical underwater depth fog: emerges naturally out of deep ocean haze!
                const dist_fog = std.math.clamp((9.5 - pose.pos.z) * 0.024, 0.01, 0.46);
                rr.drawMesh(.{
                    .mesh = gpu_mesh,
                    .model_mat = model_mat.m,
                    .view_proj = view_proj.m,
                    .cam_pos = .{ cam_eye.x, cam_eye.y, cam_eye.z },
                    .light_dir = .{ 0.26, 0.88, 0.44 },
                    .fog_rgb = .{ 0.022, 0.155, 0.285 },
                    .fog_amount = dist_fog,
                    .alpha = 1.0,
                    .time = self.time,
                    .viewport_x = x,
                    .viewport_y = y,
                    .viewport_w = width,
                    .viewport_h = height,
                    .clear_depth = true,
                    .uploaded_flag = &sm.gpu_uploaded,
                }, bones[0..bone_count]);
            }
        }
    }

    // 3. Faint mist and vignette in front of the whale while it passes close by.
    rr.transitionWave(x, y, width, height, self.time, u);

    // 4. Fine sunlit underwater slipstream sparkle motes trailing off the fins.
    for (tr.motes[0..tr.mote_count]) |*m| {
        const life = 1.0 - std.math.clamp(m.age / @max(m.max_age, 0.01), 0.0, 1.0);
        const alpha = life * life * 0.58;
        if (alpha < 0.02) continue;
        const col = premul(rgbaA(0xD6F4FF, alpha));
        const d = m.r * 2.0;
        rr.linearGradient(x + m.x - m.r, y + m.y - m.r, d, d, .{ .tl = m.r, .tr = m.r, .br = m.r, .bl = m.r }, col, col, 0);
    }

    if (tr.elapsed >= tr.duration) tr.active = false;
}

/// Inputs of `Renderer.panSwipe` and `Renderer.panSwipeLight` for one frame of a camera pan.
const PanSwipe = struct {
    /// Device px the picture moves in a shutter time; + when it moves right on screen.
    blur: f32,
    /// The pan's speed as a share of its top speed.
    strength: f32,
    /// Share of the way the camera has come, 0 to 1.
    progress: f32,
    /// Seconds since the pan set off.
    time: f32,
};

/// The swipe for the camera pan in progress, or null while the camera rests or waits to set off.
fn panSwipeNow(self: *const Ocean, width: f32) ?PanSwipe {
    const p = &self.pan;
    if (!p.moving or p.elapsed <= 0) return null;
    const u = p.elapsed / pan_seconds;
    const speed = pan_ease.speed(u);
    // View widths per second, + when the camera moves right; the picture moves the other way.
    const pan_rate = (p.to - p.from) / pan_seconds * speed;
    const max_blur = 0.08 * width;
    return .{
        .blur = std.math.clamp(-pan_rate * width * pan_swipe_exposure, -max_blur, max_blur),
        .strength = speed / pan_ease.peak(),
        .progress = pan_ease.progress(u),
        .time = p.elapsed,
    };
}

// ---------------------------------------------------------------------------
// Unit tests (pure state transitions, culling, zero-allocation simulation)
// ---------------------------------------------------------------------------

fn makeTestOcean(a: std.mem.Allocator) Ocean {
    var o = Ocean{
        .a = a,
        .width = 1000,
        .height = 640,
        .rng = 0x5EED_CAFE,
        .intro = .{ .phase = .settled },
    };
    const all_species = [_]Species{
        .abyss_deep,
        .whale_shark,
        .far_deep,
        .far_mid,
        .mid_deep,
        .mid_ocean,
        .near_mid,
        .near_front,
        .curious,
    };
    for (all_species, 0..) |sp, i| {
        o.sharks[i] = .{
            .species = sp,
            .model_kind = o.pickSlotModel(sp),
            .x = 500,
            .y = 320,
            .yaw = -half_pi,
            .speed = 180,
            .base_speed = 1.0,
            .target_x = 1400,
            .target_y = 320,
        };
    }
    for (&o.schools) |*sc| {
        sc.* = .{ .cx = 300, .cy = 300 };
        for (&sc.fish) |*f| f.* = .{ .x = 300, .y = 300 };
    }
    o.seedKelp();
    for (&o.plankton) |*p| p.* = .{ .x = 200, .y = 200, .vy = 10 };
    return o;
}

test "chase aim keeps the hero body inside the window" {
    // At 1000x640 the insets are 0.7 * 0.18 * 640 = 80.64 across and 0.15 * 640 = 96 down.
    const corner = chaseAim(0, 0, 1000, 640);
    try std.testing.expectApproxEqAbs(@as(f32, 80.64), corner.x, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 96.0), corner.y, 0.01);
    const far = chaseAim(1000, 640, 1000, 640);
    try std.testing.expectApproxEqAbs(@as(f32, 919.36), far.x, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 544.0), far.y, 0.01);
    const mid = chaseAim(500, 320, 1000, 640);
    try std.testing.expectApproxEqAbs(@as(f32, 500), mid.x, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 320), mid.y, 0.0001);
    // A window too narrow for the band collapses to its centre.
    const tiny = chaseAim(3, 3, 20, 100);
    try std.testing.expectApproxEqAbs(@as(f32, 10), tiny.x, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 15), tiny.y, 0.0001);
}

test "pointerLeft fades the pointer chase out at once" {
    var o = makeTestOcean(std.testing.allocator);
    o.sharks[8].follows_mouse = true;
    o.pointerMoved(500, 320, 1_000_000_000);
    for (0..60) |_| o.update(1.0 / 60.0);
    try std.testing.expect(o.sharks[8].follow_mix > 0.99);
    o.pointerLeft();
    for (0..60) |_| o.update(1.0 / 60.0);
    try std.testing.expectApproxEqAbs(@as(f32, 0), o.sharks[8].follow_mix, 0.0001);
}

test "a shark that stops chasing heads out of the window instead of turning back" {
    var o = makeTestOcean(std.testing.allocator);
    o.sharks[8].follows_mouse = true;
    o.pointerMoved(500, 320, 1_000_000_000);
    for (0..60) |_| o.update(1.0 / 60.0);
    o.pointerLeft();
    var frames: usize = 0;
    while (o.sharks[8].life == .active and frames < 15 * 60) : (frames += 1) o.update(1.0 / 60.0);
    try std.testing.expect(o.sharks[8].life != .active);
}

/// Size of shark `s` relative to its size in its own lane.
fn laneScale(s: *const Shark) f32 {
    return (cam_z - s.lane_z) / (cam_z - s.depth_z);
}

test "a chaser swims out at its own depth when the pointer goes into the input" {
    var o = makeTestOcean(std.testing.allocator);
    const s = &o.sharks[8];
    s.follows_mouse = true;
    s.lane_z = 3.2;
    s.depth_z = 3.2;
    var now: i64 = 1_000_000_000;
    // The pointer waits near the top edge, then slides down into the input.
    for (0..150) |_| {
        now += 16_666_667;
        o.pointerMoved(500, 80, now);
        o.update(1.0 / 60.0);
    }
    try std.testing.expect(s.follow_mix > 0.99);
    for (0..24) |i| {
        now += 16_666_667;
        o.pointerMoved(500, 80 + @as(f32, @floatFromInt(i)) * 250.0 / 24.0, now);
        o.update(1.0 / 60.0);
    }
    o.mouse_in_composer = true;

    var frames: usize = 0;
    while (s.life == .active and frames < 10 * 60) : (frames += 1) {
        o.update(1.0 / 60.0);
        // It neither comes at the viewer nor sinks away: its size stays as it was.
        try std.testing.expect(@abs(laneScale(s) - 1.0) < 0.06);
    }
    // It is gone within a few seconds, across the screen.
    try std.testing.expect(frames < 6 * 60);
    try std.testing.expect(s.x < 0 or s.x > o.width);

    // While the pointer stays in the input the shark stays out of the window, then chases again once it returns.
    for (0..10 * 60) |_| o.update(1.0 / 60.0);
    try std.testing.expectEqual(SharkLife.dormant, s.life);
    o.mouse_in_composer = false;
    o.pointerMoved(500, 320, now);
    o.update(1.0 / 60.0);
    try std.testing.expectEqual(SharkLife.active, s.life);
}

test "the chaser keeps its distance from the viewer as the pointer goes up and down" {
    // A hand moves the pointer up and down beside the input, then through it.
    for ([_]f32{ 150, 500 }) |x| {
        var o = makeTestOcean(std.testing.allocator);
        const s = &o.sharks[8];
        s.follows_mouse = true;
        s.lane_z = 3.2;
        s.depth_z = 3.2;
        var now: i64 = 1_000_000_000;
        var last_scale: ?f32 = null;
        var last_pitch: f32 = 0;
        var checked: usize = 0;
        for (0..50 * 60) |frame| {
            now += 16_666_667;
            o.last_ns = now;
            const t = @as(f32, @floatFromInt(frame)) / 60.0;
            const y = 320 - 200 * @cos(t * std.math.tau / 4.7);
            o.mouse_in_composer = x > 250 and x < 750 and y > 260 and y < 380;
            o.pointerMoved(x, y, now);
            o.update(1.0 / 60.0);
            if (s.life != .active) {
                last_scale = null;
                continue;
            }
            // Its size stays within a few percent of its size in its lane, and changes gently.
            const scale = laneScale(s);
            try std.testing.expect(@abs(scale - 1.0) < 0.06);
            if (last_scale) |last| {
                try std.testing.expect(@abs(scale / last - 1.0) < 0.004);
                try std.testing.expect(@abs(s.pitch - last_pitch) < 0.1);
            }
            last_scale = scale;
            last_pitch = s.pitch;
            checked += 1;
        }
        try std.testing.expect(checked > 30 * 60);
    }
}

test "a chaser called back from leaving turns and swims back without snapping its size or nose" {
    var o = makeTestOcean(std.testing.allocator);
    const s = &o.sharks[8];
    s.follows_mouse = true;
    var now: i64 = 1_000_000_000;
    for (0..150) |_| {
        now += 16_666_667;
        o.pointerMoved(500, 80, now);
        o.update(1.0 / 60.0);
    }
    for (0..24) |i| {
        now += 16_666_667;
        o.pointerMoved(500, 80 + @as(f32, @floatFromInt(i)) * 250.0 / 24.0, now);
        o.update(1.0 / 60.0);
    }
    // Into the input for a second: the shark sets off out of the window, still in view.
    o.mouse_in_composer = true;
    for (0..60) |_| o.update(1.0 / 60.0);
    try std.testing.expect(s.leaving);
    try std.testing.expect(s.life == .active);

    // The pointer comes back out over the water.
    o.mouse_in_composer = false;
    var last_scale = laneScale(s);
    var last_pitch = s.pitch;
    var last_x = s.x;
    var last_y = s.y;
    const anchor = chaseAim(500, 320, o.width, o.height);
    var nearest: f32 = std.math.inf(f32);
    for (0..4 * 60) |frame| {
        now += 16_666_667;
        o.pointerMoved(500, 320, now);
        o.update(1.0 / 60.0);
        try std.testing.expectEqual(SharkLife.active, s.life);
        if (frame >= 2 * 60) nearest = @min(nearest, @sqrt((s.x - anchor.x) * (s.x - anchor.x) + (s.y - anchor.y) * (s.y - anchor.y)));
        // Size, nose and position all change as a swim does, a little each frame.
        const scale = laneScale(s);
        try std.testing.expect(@abs(scale / last_scale - 1.0) < 0.01);
        try std.testing.expect(@abs(s.pitch - last_pitch) < 0.1);
        try std.testing.expect(@abs(s.x - last_x) < 14.0 and @abs(s.y - last_y) < 14.0);
        last_scale = scale;
        last_pitch = s.pitch;
        last_x = s.x;
        last_y = s.y;
    }
    // By then it is chasing the pointer again, within its loop: it swims by it.
    try std.testing.expect(@abs(s.dz) <= chase_depth_max + 1e-3);
    try std.testing.expect(s.follow_mix > 0.99);
    try std.testing.expect(nearest < 110);
}

test "resizing the window keeps every swimmer at its place in the water" {
    var o = makeTestOcean(std.testing.allocator);
    const s = &o.sharks[3];
    s.x = 130;
    s.y = 410;
    s.depth_z = 0.6;
    s.target_x = 1400;
    const before_cam = PaintCamera.init(1000, 640, 0);
    const before = sharkModelMatrix(s, &before_cam, 1000, 640);
    const fish_x = o.schools[0].fish[0].x;
    o.resize(1600, 900);
    const after_cam = PaintCamera.init(1600, 900, 0);
    const after = sharkModelMatrix(s, &after_cam, 1600, 900);
    // The shark is drawn at the same place in the scene, so it keeps its place over the water.
    try std.testing.expectApproxEqAbs(before.m[12], after.m[12], 1e-4);
    try std.testing.expectApproxEqAbs(before.m[13], after.m[13], 1e-4);
    try std.testing.expectApproxEqAbs(before.m[14], after.m[14], 1e-4);
    // Its targets and the fish move with it.
    try std.testing.expectApproxEqAbs(@as(f32, 800 + 900 * 900.0 / 640.0), s.target_x, 1e-2);
    try std.testing.expectApproxEqAbs(800 + (fish_x - 500) * 900.0 / 640.0, o.schools[0].fish[0].x, 1e-2);
    // Back to the first size, everything is where it started.
    o.resize(1000, 640);
    try std.testing.expectApproxEqAbs(@as(f32, 130), s.x, 1e-3);
    try std.testing.expectApproxEqAbs(@as(f32, 410), s.y, 1e-3);
}

test "the chaser comes up to a pointer at the window edge and keeps its body in view" {
    var o = makeTestOcean(std.testing.allocator);
    const s = &o.sharks[8];
    s.follows_mouse = true;
    var now: i64 = 1_000_000_000;
    var nearest: f32 = std.math.inf(f32);
    for (0..10 * 60) |frame| {
        now += 16_666_667;
        o.last_ns = now;
        if (frame % 90 == 0) o.pointerMoved(if (frame % 180 == 0) 997 else 996, 320, now);
        o.update(1.0 / 60.0);
        if (frame < 3 * 60) continue;
        nearest = @min(nearest, @abs(997 - s.x) + @abs(320 - s.y));
        // Its centre stays far enough in that its body is seen; the head may touch the edge.
        try std.testing.expect(s.x > 20 and s.x < o.width - 20);
        try std.testing.expect(s.y > 0.5 * follow_body_half_y * o.height and s.y < o.height * (1 - 0.5 * follow_body_half_y));
    }
    try std.testing.expect(nearest < 150);
}

test "the chaser loops round the pointer calmly, in front of it and behind it, keeping its distance" {
    var o = makeTestOcean(std.testing.allocator);
    const s = &o.sharks[8];
    s.follows_mouse = true;
    s.lane_z = 3.2;
    s.depth_z = 3.2;
    var now: i64 = 1_000_000_000;
    var crossings: usize = 0;
    var side: f32 = 0;
    var turn_sum: f32 = 0;
    var turn_change: f32 = 0;
    var last_rate = s.yaw_rate;
    var dz_lo: f32 = 0;
    var dz_hi: f32 = 0;
    var n: f32 = 0;
    for (0..14 * 60) |frame| {
        now += 16_666_667;
        o.last_ns = now;
        // A hand on the mouse: it moves a pixel now and then.
        if (frame % 60 == 0) o.pointerMoved(if (frame % 120 == 0) 500 else 501, 320, now);
        o.update(1.0 / 60.0);
        if (frame < 4 * 60) {
            last_rate = s.yaw_rate;
            continue;
        }
        const now_side = std.math.sign(s.x - 500);
        if (now_side != 0 and now_side != side) {
            if (side != 0) crossings += 1;
            side = now_side;
        }
        turn_sum += @abs(s.yaw_rate);
        turn_change = @max(turn_change, @abs(s.yaw_rate - last_rate) * 60);
        last_rate = s.yaw_rate;
        dz_lo = @min(dz_lo, s.dz);
        dz_hi = @max(dz_hi, s.dz);
        n += 1;
        // It stays round the pointer, at its height, and about as far from the viewer.
        try std.testing.expect(@abs(s.x - 500) < 0.4 * o.height);
        try std.testing.expect(@abs(s.y - 320) < 0.12 * o.height);
        try std.testing.expect(@abs(laneScale(s) - 1.0) < 0.06);
    }
    // It keeps swimming round, in front of the pointer and behind it, turning gently: the old
    // orbit turned at 2.5 rad/s or more.
    try std.testing.expect(crossings >= 2);
    try std.testing.expect(dz_lo < -0.1 and dz_hi > 0.1);
    try std.testing.expect(turn_sum / n < 1.3);
    // Its turn rate changes smoothly, with no jolts.
    try std.testing.expect(turn_change < 6.0);
}

test "a chaser facing the viewer when the pointer leaves the window still swims out" {
    var o = makeTestOcean(std.testing.allocator);
    const s = &o.sharks[8];
    s.follows_mouse = true;
    o.pointerMoved(500, 320, 1_000_000_000);
    for (0..120) |_| o.update(1.0 / 60.0);
    // Turned toward the viewer, as in the middle of a turn.
    s.yaw = std.math.pi;
    s.yaw_rate = 0;
    s.x = 500;
    o.pointerLeft();
    var frames: usize = 0;
    while (s.life == .active and frames < 10 * 60) : (frames += 1) o.update(1.0 / 60.0);
    try std.testing.expect(s.life != .active);
}

test "the chaser swoops up and down to the pointer's height smoothly, in the middle and by the edges" {
    // The pointer flicks between a high and a low row and waits there, as a hand does.
    const rows = [_]f32{ 500, 140, 500, 140, 500 };
    for ([_]f32{ 120, 500, 900 }) |x| {
        var o = makeTestOcean(std.testing.allocator);
        const s = &o.sharks[8];
        s.follows_mouse = true;
        s.lane_z = 3.2;
        s.depth_z = 3.2;
        var now: i64 = 1_000_000_000;
        for (0..5 * 60) |_| {
            now += 16_666_667;
            o.last_ns = now;
            o.pointerMoved(x, rows[0], now);
            o.update(1.0 / 60.0);
        }
        var last_rate = s.pitch_rate;
        for (rows[0 .. rows.len - 1], rows[1..]) |from, to| {
            var arrived: ?f32 = null;
            var overshoot: f32 = 0;
            for (0..210) |frame| {
                const t = @as(f32, @floatFromInt(frame + 1)) / 60.0;
                const k = std.math.clamp(t / 0.35, 0.0, 1.0);
                now += 16_666_667;
                o.last_ns = now;
                o.pointerMoved(x, from + (to - from) * k * k * (3 - 2 * k), now);
                o.update(1.0 / 60.0);
                if (arrived == null and @abs(s.y - to) < 40) arrived = t;
                overshoot = @max(overshoot, (s.y - to) * std.math.sign(to - from));
                // Its nose stays within its steepest slope and turns without a snap.
                try std.testing.expect(@abs(s.pitch) <= chase_max_pitch + 1e-3);
                try std.testing.expect(@abs(s.pitch_rate - last_rate) * 60 < 25);
                last_rate = s.pitch_rate;
            }
            // It gets there within two seconds, swings a little past, and levels off.
            try std.testing.expect((arrived orelse 99) < 2.1);
            try std.testing.expect(overshoot < 20);
            try std.testing.expect(@abs(s.pitch) < 0.1);
        }
    }
}

test "with the pointer still the chaser rises and falls slowly instead of nodding" {
    var o = makeTestOcean(std.testing.allocator);
    const s = &o.sharks[8];
    s.follows_mouse = true;
    var now: i64 = 1_000_000_000;
    var last_follow_y: ?f32 = null;
    for (0..15 * 60) |frame| {
        now += 16_666_667;
        o.last_ns = now;
        if (frame % 60 == 0) o.pointerMoved(if (frame % 120 == 0) 500 else 501, 320, now);
        o.update(1.0 / 60.0);
        if (frame < 2 * 60) continue;
        // The height it swims for drifts slowly, not with each beat of its tail.
        if (last_follow_y) |last| try std.testing.expect(@abs(s.follow_y - last) < 0.3);
        last_follow_y = s.follow_y;
        // Its nose barely tips, and slowly.
        try std.testing.expect(@abs(s.pitch) < 0.1);
        try std.testing.expect(@abs(s.pitch_rate) < 0.4);
    }
}

test "the camera pan waits, eases in and out, and slides near swimmers farther than far ones" {
    var o = makeTestOcean(std.testing.allocator);
    for (&o.sharks, 0..) |*s, i| s.depth_z = -15.0 + 2.0 * @as(f32, @floatFromInt(i));
    var x0: [shark_count]f32 = undefined;
    for (o.sharks, 0..) |s, i| x0[i] = s.x;
    const school_x0 = o.schools[0].cx;

    o.panTo(1, 0.5);
    var steps: [240]f32 = undefined;
    var last: f32 = 0;
    for (&steps) |*step| {
        o.advancePan(1.0 / 60.0, true);
        step.* = o.panShare() - last;
        last = o.panShare();
    }
    try std.testing.expectEqual(@as(f32, 1), o.panShare());
    try std.testing.expect(!o.pan.moving);
    // It waits half a second, then starts and stops gently: its first and last steps are a
    // small share of its fastest.
    for (steps[0..29]) |step| try std.testing.expectEqual(@as(f32, 0), step);
    var fastest: f32 = 0;
    var first: f32 = 0;
    var final: f32 = 0;
    var moving_steps: usize = 0;
    for (steps) |step| {
        fastest = @max(fastest, step);
        if (step > 0 and first == 0) first = step;
        if (step > 0) final = step;
        if (step > 0) moving_steps += 1;
    }
    try std.testing.expect(first < 0.1 * fastest and final < 0.1 * fastest);
    try std.testing.expect(moving_steps <= @as(usize, @intFromFloat(@ceil(pan_seconds * 60))) + 1);
    // It rushes through the middle and drifts in at the end: the last third of its time covers
    // a short but visible stretch.
    var last_third: f32 = 0;
    var seen: usize = 0;
    for (steps) |step| {
        if (step == 0) continue;
        seen += 1;
        if (seen * 3 > moving_steps * 2) last_third += step;
    }
    try std.testing.expect(last_third > 0.05 and last_third < 0.2);

    // Each shark slid left by the view width at the input's distance, scaled by its own distance.
    for (o.sharks, 0..) |s, i| {
        const expected = o.width * composer_rest_dist / @max(cam_z - s.depth_z, 1.0);
        try std.testing.expectApproxEqAbs(x0[i] - expected, s.x, 0.05);
    }
    try std.testing.expect(x0[0] - o.sharks[0].x < x0[shark_count - 1] - o.sharks[shark_count - 1].x);
    try std.testing.expectApproxEqAbs(school_x0 - o.width * composer_rest_dist / o.schools[0].rest_dist, o.schools[0].cx, 0.05);

    // Without the GPU there is no whale to wait for: the camera sets off at once.
    var cpu_only = makeTestOcean(std.testing.allocator);
    cpu_only.panTo(1, 0.5);
    cpu_only.advancePan(1.0 / 60.0, false);
    try std.testing.expect(cpu_only.panShare() > 0);

    // Back again, everything is where it was.
    o.panTo(0, 0);
    for (0..240) |_| o.advancePan(1.0 / 60.0, true);
    try std.testing.expectEqual(@as(f32, 0), o.panShare());
    for (o.sharks, 0..) |s, i| try std.testing.expectApproxEqAbs(x0[i], s.x, 0.05);
}

test "the top overlay draws the camera pan as a swipe and finishes with it" {
    var o = makeTestOcean(std.testing.allocator);
    var rr = gpu.Renderer.init(std.testing.allocator);
    defer rr.deinit();
    rr.gpu_active = true;

    // At cruise the camera moves right at full speed: the picture smears left by as far as it
    // moves in a shutter time.
    const cruise_frames: usize = @intFromFloat(0.5 * (pan_ease.accel + 1.0 - pan_ease.brake) * pan_seconds * 60);
    const cruise_blur = pan_ease.peak() / pan_seconds * 1000 * pan_swipe_exposure;
    o.panTo(1, 0);
    for (0..cruise_frames) |_| o.advancePan(1.0 / 60.0, true);
    rr.begin(1000, 640, 1);
    try std.testing.expect(!paintTransitionOverlay(&o, &rr, 0, 0, 1000, 640, 1, 0).finished);
    // The picture pass samples the frame below; the light pass is drawn last, over the whale.
    try std.testing.expectEqual(@as(usize, 2), rr.verts.items.len / gpu.floats_per_quad);
    try std.testing.expectEqual(gpu.OpKind.backdrop, rr.ops.items[0].kind);
    const picture = rr.verts.items[0..gpu.floats_per_quad];
    const light = rr.verts.items[gpu.floats_per_quad..];
    for ([_][]const f32{ picture, light }, 0..) |swipe, pass| {
        try std.testing.expectEqual(gpu.mode_swipe, swipe[11]);
        try std.testing.expectApproxEqAbs(-cruise_blur, swipe[10], 0.5);
        try std.testing.expectApproxEqAbs(@as(f32, 1), swipe[29], 1e-4);
        try std.testing.expectEqual(@as(f32, @floatFromInt(pass)), swipe[31]);
    }

    // Once the camera has arrived there is nothing left to draw.
    for (0..120) |_| o.advancePan(1.0 / 60.0, true);
    rr.begin(1000, 640, 1);
    try std.testing.expect(paintTransitionOverlay(&o, &rr, 0, 0, 1000, 640, 1, 0).finished);
    try std.testing.expectEqual(@as(usize, 0), rr.verts.items.len);

    // On the way back the picture smears right.
    o.panTo(0, 0);
    for (0..cruise_frames) |_| o.advancePan(1.0 / 60.0, true);
    rr.begin(1000, 640, 1);
    _ = paintTransitionOverlay(&o, &rr, 0, 0, 1000, 640, 1, 0);
    try std.testing.expectApproxEqAbs(cruise_blur, rr.verts.items[rr.verts.items.len - gpu.floats_per_quad + 10], 0.5);
}

test "the kelp at rest stands where its side puts it, and a pan slides it by its distance" {
    const o = makeTestOcean(std.testing.allocator);
    const view = View{ .x = 0, .y = 0, .w = 1000, .h = 640, .pull = 0 };
    for (o.kelp) |k| {
        try std.testing.expectApproxEqAbs(500 + k.side * 500 / k.dist, kelpRootX(view, k.side, k.dist), 0.01);
    }
    // A stalk at the input's distance slides one view width, as the input does: from 700 to -300.
    var panned = view;
    panned.pan_px = 1000;
    try std.testing.expectApproxEqAbs(@as(f32, -300), kelpRootX(panned, 2.0, composer_rest_dist), 0.01);
    // A stalk twice as far slides half as far: from 620 to 520.
    panned.pan_px = 200;
    try std.testing.expectApproxEqAbs(@as(f32, 520), kelpRootX(panned, 2.4, 2.0 * composer_rest_dist), 0.01);
    // One sliding out of the left side comes back in on the right: from -300 by a period of 2000 px.
    panned.pan_px = 1500;
    try std.testing.expectApproxEqAbs(@as(f32, 1200), kelpRootX(panned, 2.0, composer_rest_dist), 0.01);
}

test "pickSlotModel gives basking to mid_deep and mixes the realistic species into the background" {
    var o = makeTestOcean(std.testing.allocator);
    try std.testing.expectEqual(ModelKind.basking, o.pickSlotModel(.mid_deep));
    try std.testing.expectEqual(ModelKind.whale, o.pickSlotModel(.whale_shark));
    try std.testing.expectEqual(ModelKind.cute, o.pickSlotModel(.curious));
    var seen = [_]usize{0} ** 5;
    for (0..400) |_| seen[@intFromEnum(o.pickSlotModel(.near_mid))] += 1;
    try std.testing.expect(seen[@intFromEnum(ModelKind.hammerhead)] > 0);
    try std.testing.expect(seen[@intFromEnum(ModelKind.tiger)] > 0);
    try std.testing.expect(seen[@intFromEnum(ModelKind.cute)] < 200);
    try std.testing.expectEqual(@as(usize, 0), seen[@intFromEnum(ModelKind.basking)]);
}

test "basking shark is sized like the whale shark at its depth" {
    var o = makeTestOcean(std.testing.allocator);
    for (0..50) |_| {
        const size = o.pickSlotSize(.mid_deep, .basking);
        try std.testing.expect(size >= 1.08 and size <= 1.18);
    }
    try std.testing.expect(isGiant(.basking));
    try std.testing.expect(isGiant(.whale));
    try std.testing.expect(!isGiant(.tiger));
}

test "U-turns start only where the whole bulge stays in the middle of the window" {
    var o = makeTestOcean(std.testing.allocator);
    var s = Shark{ .species = .near_mid, .model_kind = .tiger, .speed = 180, .yaw = -half_pi };
    s.x = 500;
    try std.testing.expect(o.arcFits(&s));
    s.x = 150; // near the left end: the bulge would run off the screen
    try std.testing.expect(!o.arcFits(&s));
    s.x = 780; // near the right end, heading right
    try std.testing.expect(!o.arcFits(&s));
}

test "basking mouth stays closed off screen and opens while visible" {
    var s = Shark{ .species = .mid_deep, .model_kind = .basking, .x = -300, .y = 320 };
    for (0..120) |_| stepMouth(&s, 1000, 640, 1.0 / 60.0);
    try std.testing.expectEqual(@as(f32, 0), s.mouth);
    s.x = 500;
    for (0..30) |_| stepMouth(&s, 1000, 640, 1.0 / 60.0);
    try std.testing.expect(s.mouth > 0.3 * basking_mouth_open_rad);
    for (0..120) |_| stepMouth(&s, 1000, 640, 1.0 / 60.0);
    try std.testing.expectApproxEqAbs(basking_mouth_open_rad, s.mouth, 0.0001);
    s.x = -300;
    for (0..120) |_| stepMouth(&s, 1000, 640, 1.0 / 60.0);
    try std.testing.expectEqual(@as(f32, 0), s.mouth);
}

test "basking jaw is attached to the head and matches its clip while closed" {
    var o: Ocean = undefined;
    try o.init(std.testing.allocator, 1000, 640);
    defer o.deinit();
    const sm = &o.basking_model;
    const rig = sm.jaw orelse return error.TestUnexpectedResult;
    const jaw_node = sm.model.spine_bones.jaw orelse return error.TestUnexpectedResult;
    var s = Shark{ .species = .mid_deep, .model_kind = .basking, .x = 500, .y = 320 };
    var bones: [gpu.max_mesh_bones][16]f32 = undefined;
    _ = sampleSharkBones(sm, &s, bones[0..]);
    const clip_skin = sm.model.globals[jaw_node].mul(sm.model.skin_joints[rig.skin].inv_bind);
    for (clip_skin.m, bones[rig.skin]) |want, got| {
        try std.testing.expectApproxEqAbs(want, got, 0.003);
    }
}

test "active to grace transition lasts 1.5s and then sleeps" {
    var o = makeTestOcean(std.testing.allocator);
    const s = &o.sharks[6]; // near_mid
    s.x = o.width + shark_margin_x + 20.0;
    s.y = 320.0;
    s.yaw = -half_pi; // heading +X (outward)
    s.pitch = 0;
    s.speed = 160.0;

    const rng_before = o.rng;
    o.update(0.05);
    try std.testing.expectEqual(SharkLife.grace, s.life);
    try std.testing.expectApproxEqAbs(offscreen_grace_seconds, s.offscreen_timer, 0.0001);
    try std.testing.expectEqual(rng_before, o.rng);

    // Advance 1.45 s: still in grace.
    var i: usize = 0;
    while (i < 29) : (i += 1) o.update(0.05);
    try std.testing.expectEqual(SharkLife.grace, s.life);

    // Grace expires within one more 0.05 s step. Thirty f32 decrements of 0.05 leave the
    // countdown a rounding residue (~1e-7) above zero, so allow one further step.
    var extra: usize = 0;
    while (s.life == .grace and extra < 2) : (extra += 1) o.update(0.05);
    try std.testing.expectEqual(SharkLife.dormant, s.life);
    try std.testing.expect(s.offscreen_timer > 0.0);
    try std.testing.expectEqual(@as(usize, 1), o.countOffscreenSharks());
}

test "grace cancels back to active when shark re-enters bounds without respawn" {
    var o = makeTestOcean(std.testing.allocator);
    const s = &o.sharks[4]; // mid_deep (.basking)
    s.life = .grace;
    s.offscreen_timer = 1.0;
    s.x = o.width + shark_margin_x + 2.0;
    s.y = 320.0;
    s.yaw = half_pi; // heading -X (inward)
    s.pitch = 0;
    s.speed = 200.0;
    const saved_target_x = s.target_x;

    o.update(0.05); // moves -10 px -> back inside
    try std.testing.expectEqual(SharkLife.active, s.life);
    try std.testing.expectEqual(@as(f32, 0.0), s.offscreen_timer);
    try std.testing.expectEqual(saved_target_x, s.target_x);
}

test "dormant freezes state except countdown and respawns once on expiry" {
    var o = makeTestOcean(std.testing.allocator);
    const s = &o.sharks[6]; // near_mid
    s.life = .dormant;
    s.offscreen_timer = 0.12;
    s.x = 1500.0;
    s.y = 300.0;
    s.stroke_phase = 2.5;
    s.excitement = 0.8;

    o.update(0.05);
    try std.testing.expectEqual(SharkLife.dormant, s.life);
    try std.testing.expectEqual(@as(f32, 1500.0), s.x);
    try std.testing.expectEqual(@as(f32, 2.5), s.stroke_phase);
    try std.testing.expectEqual(@as(f32, 0.8), s.excitement);

    // Expire countdown -> single transition to active via spawnOffscreenEntry.
    o.update(0.05);
    o.update(0.05);
    try std.testing.expectEqual(SharkLife.active, s.life);
    try std.testing.expectEqual(@as(f32, 0.0), s.offscreen_timer);
    try std.testing.expectEqual(Species.near_mid, s.species);
    try std.testing.expect(s.model_kind != .whale and s.model_kind != .basking);
    try std.testing.expect(s.speed > 0.0);
}

test "the camera waits far back until the backend settles, then flies" {
    var o = makeTestOcean(std.testing.allocator);
    o.intro = .{};
    advanceIntro(&o, 0.5, false, true);
    try std.testing.expectEqual(IntroPhase.loading, o.intro.phase);
    try std.testing.expectEqual(intro_travel, introPull(&o.intro));
    advanceIntro(&o, 0.016, true, true);
    try std.testing.expectEqual(IntroPhase.launch, o.intro.phase);
    try std.testing.expect(o.takeReveal());
}

test "sharks already swim far away in the first frames, before the flight" {
    var o = makeTestOcean(std.testing.allocator);
    o.intro = .{};
    const s = &o.sharks[6];
    const x0 = s.x;
    for (0..30) |_| o.update(1.0 / 60.0);
    try std.testing.expectEqual(IntroPhase.loading, o.intro.phase);
    try std.testing.expect(@abs(s.x - x0) > 20.0);
    try std.testing.expect(sharkVisible(s, o.width, o.height, introPull(&o.intro)));
}

test "while silhouettes stand in for the sharks, the haze hides all the shading of the meshes" {
    // The flattest fog a shark is drawn with, nearest the viewer, and the whole time a silhouette shows.
    const s = Shark{ .species = .curious, .fog_amount = 0.0, .dz = roam_depth_max };
    var intro = Intro{};
    try std.testing.expectEqual(@as(f32, 1), meshFogBlend(sharkLiveFog(&s, waterClarity(introPull(&intro)))));
    intro = .{ .phase = .launch };
    while (introStill(&intro) > 0) : (intro.elapsed += 1.0 / 240.0) {
        try std.testing.expectEqual(@as(f32, 1), meshFogBlend(sharkLiveFog(&s, waterClarity(introPull(&intro)))));
    }
}

test "a silhouette is placed by the same camera as the meshes" {
    const view = View{ .x = 0, .y = 0, .w = 1000, .h = 640, .pull = 12 };
    const cam = PaintCamera.init(view.w, view.h, view.pull);
    const points = [_]model3d.Vec3{ .{}, .{ .x = 3.1, .y = -1.2, .z = -9.5 }, .{ .x = -6.0, .y = 2.2, .z = 4.0 } };
    for (points) |p| {
        const at = projectPoint(view, &cam, p) orelse return error.TestUnexpectedResult;
        const clip = cam.view_proj.transformPoint(p);
        try std.testing.expectApproxEqAbs((clip.x * 0.5 + 0.5) * view.w, at.x, 0.05);
        try std.testing.expectApproxEqAbs((0.5 - clip.y * 0.5) * view.h, at.y, 0.05);
    }
}

test "the launcher's silhouettes are posed as the meshes" {
    const view = View{ .x = 0, .y = 0, .w = 1366, .h = 680, .pull = shark_outline.loading_pull };
    const cam = PaintCamera.init(view.w, view.h, view.pull);
    const s = Shark{ .species = .near_mid, .model_kind = .tiger, .x = 300, .y = 420, .depth_z = 0.6, .yaw = -1.9, .pitch = 0.2, .size = 0.53 };
    const a = sharkModelMatrix(&s, &cam, view.w, view.h);
    const b = shark_outline.modelMatrix(.{ .kind = .tiger, .x = 300, .y = 420, .depth_z = 0.6, .yaw = -1.9, .pitch = 0.2, .size = 0.53 }, view.w, view.h);
    for (a.m, b.m) |x, y| try std.testing.expectApproxEqAbs(x, y, 1e-5);
    // And the silhouette lands where the camera shows the shark's body.
    var o: shark_outline.Silhouette = undefined;
    if (!shark_outline.silhouette(&o, .{ .kind = .tiger, .x = 300, .y = 420, .depth_z = 0.6, .yaw = -1.9, .pitch = 0.2, .size = 0.53 }, view.w, view.h, view.pull)) return error.TestUnexpectedResult;
    const at = projectPoint(view, &cam, a.transformPoint(.{ .y = shark_outline.midY(.tiger) })) orelse return error.TestUnexpectedResult;
    try std.testing.expectApproxEqAbs(at.y / view.h, o.mid_v, 1e-4);
    try std.testing.expect(at.x > o.x0 and at.x < o.x1 and at.y > o.y0 and at.y < o.y1);
}

test "without the GPU the view starts at rest" {
    var o = makeTestOcean(std.testing.allocator);
    o.intro = .{};
    advanceIntro(&o, 0.016, true, false);
    try std.testing.expectEqual(IntroPhase.settled, o.intro.phase);
    try std.testing.expectEqual(@as(f32, 0), introPull(&o.intro));
    try std.testing.expect(o.takeReveal());
}

test "the flight reaches 40 km/h, reveals the UI once, and stops exactly at rest" {
    var o = makeTestOcean(std.testing.allocator);
    o.intro = .{};
    advanceIntro(&o, 0.016, true, true);
    var top_speed: f32 = 0;
    var reveals: usize = 1;
    _ = o.takeReveal();
    var last_pull = introPull(&o.intro);
    var steps: usize = 0;
    while (o.intro.phase != .settled and steps < 60 * 10) : (steps += 1) {
        advanceIntro(&o, 1.0 / 60.0, true, true);
        top_speed = @max(top_speed, introSpeed(&o.intro));
        if (o.takeReveal()) reveals += 1;
        // The camera only moves forward.
        const pull = introPull(&o.intro);
        try std.testing.expect(pull <= last_pull + 1e-4);
        last_pull = pull;
    }
    try std.testing.expectEqual(IntroPhase.settled, o.intro.phase);
    try std.testing.expect(top_speed >= 40.0 / 3.6);
    try std.testing.expectEqual(@as(usize, 1), reveals);
    try std.testing.expectEqual(@as(f32, 0), introSpeed(&o.intro));
    try std.testing.expectEqual(@as(f32, 0), introPull(&o.intro));
}

test "eased moves cover the whole way and their speed profiles match them" {
    for ([_]Ease{ intro_ease, pan_ease }) |ease| {
        try std.testing.expectApproxEqAbs(@as(f32, 0), ease.progress(0), 1e-6);
        try std.testing.expectApproxEqAbs(@as(f32, 1), ease.progress(1), 1e-5);
        // Seams between speeding up, cruising and braking are continuous.
        const a = ease.accel;
        const b = ease.brake;
        try std.testing.expectApproxEqAbs(ease.progress(a - 1e-4), ease.progress(a + 1e-4), 1e-3);
        try std.testing.expectApproxEqAbs(ease.progress(1 - b - 1e-4), ease.progress(1 - b + 1e-4), 1e-3);
        // The derivative of the progress is the speed.
        var u: f32 = 0.02;
        while (u < 0.98) : (u += 0.05) {
            const h: f32 = 1e-3;
            const slope = (ease.progress(u + h) - ease.progress(u - h)) / (2 * h);
            try std.testing.expectApproxEqAbs(ease.speed(u), slope, 0.02);
        }
    }
}

test "the input starts small and far away and arrives at full size" {
    var o = makeTestOcean(std.testing.allocator);
    o.intro = .{};
    try std.testing.expect(composerScale(&o) < 0.2);
    advanceIntro(&o, 0.016, true, true);
    var last = composerScale(&o);
    while (o.intro.phase != .settled) {
        advanceIntro(&o, 1.0 / 60.0, true, true);
        const k = composerScale(&o);
        try std.testing.expect(k >= last - 1e-5);
        last = k;
    }
    try std.testing.expectEqual(@as(f32, 1), composerScale(&o));
}

test "path kelp is all behind the resting camera and edge kelp keeps its resting layout" {
    var o = makeTestOcean(std.testing.allocator);
    for (o.passby_kelp) |k| try std.testing.expect(k.dist + 0 < kelp_near_clip);
    // At the start of the flight the whole path is still ahead of the camera.
    for (o.passby_kelp) |k| try std.testing.expect(k.dist + intro_travel > 5.0);
    // Edge stalks at rest stand on the seafloor below the window and show their top above its bottom edge.
    const view = View{ .x = 0, .y = 0, .w = 1000, .h = 640, .pull = 0 };
    for (o.kelp[kelp_far_count..]) |k| {
        if (k.dist > kelp_clear_dist) continue;
        const unit_px = view.focal() / k.dist;
        const root_y = view.centerY() + ocean_floor_depth * unit_px;
        const top_y = root_y - k.height * unit_px;
        try std.testing.expect(root_y > 640);
        try std.testing.expect(top_y < 640 and top_y > 640 - 300);
    }
    for (1..o.kelp.len) |i| try std.testing.expect(o.kelp[i - 1].dist >= o.kelp[i].dist);
}

test "warp particles keep flying in front of the camera and respawn far away" {
    var o = makeTestOcean(std.testing.allocator);
    o.intro = .{};
    for (&o.intro_particles, 0..) |*p, i| {
        spawnIntroParticle(&o, p, intro_particle_near + 0.5 + @as(f32, @floatFromInt(i)) * 0.3);
    }
    advanceIntro(&o, 0.016, true, true);
    var steps: usize = 0;
    while (o.intro.phase == .launch and steps < 60 * 4) : (steps += 1) {
        advanceIntro(&o, 1.0 / 60.0, true, true);
        for (o.intro_particles) |p| {
            try std.testing.expect(p.d >= intro_particle_near and p.d <= intro_particle_far);
        }
    }
    try std.testing.expect(steps > 60);
}

test "no shark leaves while the camera flies in" {
    var o = makeTestOcean(std.testing.allocator);
    o.intro = .{};
    o.sharks[6].x = 1150; // already past the resting frame, heading out
    advanceIntro(&o, 0.016, true, true);
    while (o.intro.phase == .launch) {
        advanceIntro(&o, 1.0 / 60.0, true, true);
        o.update(1.0 / 60.0);
        for (&o.sharks) |*s| try std.testing.expectEqual(SharkLife.active, s.life);
    }
}

test "far swim bands close in on the horizon and stay under the surface" {
    const near = swimBand(640, 12, 0.5, 0.5);
    const far = swimBand(640, 30, 0.5, 0.5);
    try std.testing.expect(far.top > near.top and far.bottom < near.bottom);
    try std.testing.expect(far.top < 320 and far.bottom > 320);
    // The surface 30 units away is seen this high on the screen.
    const surface_row = 320 - ocean_surface_height * (320 / @tan(cam_fov_y * 0.5)) / 30;
    try std.testing.expect(far.top > surface_row);
}

test "sharks come in from the sides, under the surface and over the seafloor" {
    var o = makeTestOcean(std.testing.allocator);
    o.resize(1000, 640);
    const lanes = [_]f32{ -15.5, -12.6, -7.2, 0.6, 1.8 };
    for (lanes, 0..) |lane, i| {
        const s = &o.sharks[i];
        s.lane_z = lane;
        for (0..20) |_| {
            o.spawnOffscreenEntry(s);
            const band = sharkBand(640, s.lane_z, s.size);
            try std.testing.expect(s.x < 0 or s.x > 1000);
            try std.testing.expect(s.y >= band.top and s.y <= band.bottom);
            try std.testing.expect(s.target_y >= band.top and s.target_y <= band.bottom);
        }
    }
}

test "most giant crossings keep below the input, where the whole body shows" {
    var o = makeTestOcean(std.testing.allocator);
    o.resize(1000, 640);
    o.input_rows = .{ .top = 260, .bottom = 380 };
    const s = &o.sharks[4];
    s.species = .mid_deep;
    s.lane_z = -4.2;
    const n: usize = 400;
    var clear: usize = 0;
    for (0..n) |_| {
        o.spawnOffscreenEntry(s);
        const unit_px = 320 / @tan(cam_fov_y * 0.5) / (cam_z - s.lane_z);
        if (s.y - giant_half_body * s.size * unit_px >= 380 - 0.5) clear += 1;
    }
    // About four crossings in five; the rest may pass behind the input.
    try std.testing.expect(clear >= n * 70 / 100);
    try std.testing.expect(clear <= n * 95 / 100);
}

test "a giant in front of the input when it appears dives gently below it" {
    var o = makeTestOcean(std.testing.allocator);
    o.resize(1000, 640);
    const s = &o.sharks[1];
    s.model_kind = .whale;
    s.size = 1.6;
    s.lane_z = -12.6;
    s.clear_of_input = true;
    s.y = 320;
    s.target_y = 320;
    o.input_rows = .{ .top = 260, .bottom = 380 };
    const top = o.swimRows(s).top;
    var frames: usize = 0;
    var last_y = s.y;
    var steepest: f32 = 0;
    while (s.y < top and frames < 20 * 60) : (frames += 1) {
        o.update(1.0 / 60.0);
        steepest = @max(steepest, -s.pitch);
        // No jump: it swims there.
        try std.testing.expect(@abs(s.y - last_y) < 4.0);
        last_y = s.y;
    }
    try std.testing.expect(s.y >= top);
    try std.testing.expect(steepest <= giant_return_pitch + 0.01);
}

test "a roaming shark near the surface dives back into its swim band" {
    var o = makeTestOcean(std.testing.allocator);
    o.resize(1000, 640);
    for (&o.sharks) |*other| {
        other.life = .dormant;
        other.offscreen_timer = 1e6;
    }
    const s = &o.sharks[6];
    s.* = .{
        .species = .near_mid,
        .model_kind = .tiger,
        .x = 60,
        .y = 40,
        .yaw = -half_pi,
        .speed = 180,
        .base_speed = 1.0,
        .size = 0.53,
        .lane_z = 0.6,
        .target_x = 1400,
        .target_y = 20,
        .target_timer = 1e6,
        .style_timer = 1e6,
    };
    const band = sharkBand(640, s.lane_z, s.size);
    var t: f32 = 0;
    while (t < 6.5) : (t += 1.0 / 60.0) {
        o.update(1.0 / 60.0);
        if (t > 4.0 and s.life == .active and s.x < 1000) {
            try std.testing.expect(s.y >= band.top - 30 and s.y <= band.bottom + 30);
        }
    }
}

test "sharkVisible rejects grace and dormant slots and sees wider while the camera is back" {
    var s = Shark{
        .species = .near_mid,
        .model_kind = .tiger,
        .x = 500,
        .y = 320,
        .life = .active,
    };
    try std.testing.expect(sharkVisible(&s, 1000, 640, 0));

    // Beyond the resting frame, yet in view from farther back.
    s.x = 1000 + shark_margin_x + 400;
    try std.testing.expect(!sharkVisible(&s, 1000, 640, 0));
    try std.testing.expect(sharkVisible(&s, 1000, 640, intro_travel));
    s.x = 500;

    s.life = .grace;
    try std.testing.expect(!sharkVisible(&s, 1000, 640, 0));

    s.life = .dormant;
    try std.testing.expect(!sharkVisible(&s, 1000, 640, 0));
}
