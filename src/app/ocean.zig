const std = @import("std");
const motor = @import("motor");
const water_sim = @import("ocean/water_sim.zig");
const models_impl = @import("ocean/models.zig");
const easing = @import("ocean/easing.zig");
const paint_sharks = @import("ocean/paint_sharks.zig");
const transition_impl = @import("ocean/transition.zig");
const paint_impl = @import("ocean/paint.zig");
const setup = @import("ocean/setup.zig");
const swim = @import("ocean/swim.zig");
const control = @import("ocean/control.zig");
const gpu = motor.renderer;
const shark_outline = motor.shark_outline;

comptime {
    for (@typeInfo(ModelKind).@"enum".fields, @typeInfo(shark_outline.Kind).@"enum".fields) |a, b| {
        if (!std.mem.eql(u8, a.name, b.name) or a.value != b.value) @compileError("ModelKind and shark_outline.Kind differ");
    }
}

pub const shark_count = 9;
pub const fish_school_count = 2;
pub const fish_per_school = 12;
pub const kelp_far_count = 10;
pub const kelp_edge_count = 14;
pub const kelp_count = kelp_far_count + kelp_edge_count;
pub const passby_kelp_count = 30;
pub const plankton_count = 52;
pub const wave_w: usize = 192;
pub const wave_h: usize = 120;
pub const wave_cells: usize = wave_w * wave_h;
pub const wave_step_dt: f32 = 1.0 / 60.0;

pub const Color = gpu.Color;

pub const half_pi: f32 = std.math.pi * 0.5;
pub const cam_fov_y: f32 = 0.60;
pub const cam_z: f32 = 16.0;
pub const hero_elev_rad: f32 = 0.42;

pub const offscreen_grace_seconds: f32 = 1.5;

pub const follow_blend_seconds: f32 = 0.9;
pub const follow_tired_after_seconds: f32 = 4.0;
pub const follow_leave_after_seconds: f32 = 8.0;
pub const follow_body_half_x: f32 = 0.18;
pub const follow_body_half_y: f32 = 0.15;
pub const chase_orbit_share: f32 = 0.2;
pub const chase_depth_share: f32 = 0.4;
pub const chase_orbit_min_share: f32 = 0.4;
pub const chase_center_seconds: f32 = 0.15;
pub const chase_orbit_speed: f32 = 125.0;
pub const chase_max_speed: f32 = 460.0;
pub const chase_depth_max: f32 = 0.7;
pub const roam_depth_max: f32 = 1.35;
pub const depth_speed_share: f32 = 0.32;
pub const chase_max_yaw_rate: f32 = 2.4;
pub const chase_max_pitch: f32 = 1.0;
const chase_climb_speed: f32 = 400.0;
const chase_climb_ease: f32 = 100.0;
pub const chase_climb_pitch: f32 = 0.85;
pub const chase_lean: f32 = 0.28;
pub const giant_clear_share: f32 = 0.8;
pub const giant_half_body: f32 = 0.7;
pub const giant_return_pitch: f32 = 0.30;

const whale_margin_x: f32 = 420.0;
const whale_margin_y: f32 = 310.0;
pub const shark_margin_x: f32 = 220.0;
const shark_margin_y: f32 = 185.0;

pub const intro_seconds: f32 = 2.2;
pub const intro_ease = Ease{ .accel = 0.12, .brake = 0.55 };
pub const intro_travel: f32 = 30.0;
pub const intro_still_seconds: f32 = 0.45;
/// While the agent picker waits, the sharks are seen from this far back instead of the whole
/// intro_travel, so they swim behind the cards instead of shrinking to dots in the middle.
pub const picker_shark_pull: f32 = 8.0;
/// Sharks with a slot below this are drawn as flat shadows behind the picker; the nearer ones are 3D.
pub const picker_mesh_from: usize = 5;
/// How strong the far shadows and the near 3D sharks are behind the picker.
pub const picker_shadow_alpha: f32 = 0.55;
pub const picker_mesh_alpha: f32 = 0.8;
/// After "Seleccionar", the shadows turn into the 3D sharks over this long.
pub const picker_handoff_seconds: f32 = 0.7;
const intro_particle_count = 96;
pub const intro_particle_near: f32 = 0.8;
pub const intro_particle_far: f32 = 34.0;
pub const intro_particle_exposure: f32 = 0.024;
pub const water_visibility: f32 = 11.0;
pub const composer_rest_dist: f32 = 5.0;
pub const pan_seconds: f32 = 1.55;
pub const pan_ease = Ease{ .accel = 0.25, .brake = 0.60 };
pub const whale_pass_seconds: f32 = 4.2;
pub const pan_after_whale_seconds: f32 = 0.5 * whale_pass_seconds;
pub const pan_swipe_exposure: f32 = 0.034;
pub const plankton_front_dist: f32 = 3.5;
pub const plankton_back_dist: f32 = 7.0;
pub const ocean_floor_depth: f32 = 4.0;
pub const ocean_surface_height: f32 = 2.4;

pub const Rows = struct { top: f32, bottom: f32 };

pub fn swimBand(height: f32, dist: f32, below_surface: f32, above_floor: f32) Rows {
    const unit_px = height * 0.5 / @tan(cam_fov_y * 0.5) / @max(dist, 1.0);
    const top = height * 0.5 - (ocean_surface_height - below_surface) * unit_px;
    const bottom = height * 0.5 + (ocean_floor_depth - above_floor) * unit_px;
    return .{ .top = top, .bottom = @max(bottom, top) };
}

pub fn schoolBand(school: *const School, height: f32) Rows {
    return swimBand(height, school.rest_dist, 0.5, 0.5);
}

pub fn sharkBand(height: f32, lane_z: f32, size: f32) Rows {
    return swimBand(height, cam_z - lane_z, 0.75 + 0.5 * size, 0.45 + 0.35 * size);
}

pub fn isGiant(kind: ModelKind) bool {
    return kind == .whale or kind == .basking;
}

pub fn arcRateOf(kind: ModelKind) f32 {
    return if (isGiant(kind)) 0.44 else 1.08;
}

pub const basking_mouth_open_rad: f32 = 0.82;
const basking_mouth_open_seconds: f32 = 1.2;
const basking_mouth_close_seconds: f32 = 0.5;

pub fn stepMouth(s: *Shark, width: f32, height: f32, dt: f32) void {
    if (s.model_kind != .basking) return;
    const visible = s.life == .active and s.x > 0 and s.x < width and s.y > 0 and s.y < height;
    const goal: f32 = if (visible) basking_mouth_open_rad else 0;
    const seconds = if (visible) basking_mouth_open_seconds else basking_mouth_close_seconds;
    s.mouth = moveToward(s.mouth, goal, dt * basking_mouth_open_rad / seconds);
}

pub fn sharkMargins(is_giant: bool) struct { x: f32, y: f32 } {
    return if (is_giant)
        .{ .x = whale_margin_x, .y = whale_margin_y }
    else
        .{ .x = shark_margin_x, .y = shark_margin_y };
}

pub const Point = struct { x: f32, y: f32 };

pub fn chaseInset(height: f32) Point {
    return .{ .x = 0.7 * follow_body_half_x * height, .y = follow_body_half_y * height };
}

pub fn chaseAim(px: f32, py: f32, width: f32, height: f32) Point {
    const inset = chaseInset(height);
    return .{ .x = insideBand(px, inset.x, width), .y = insideBand(py, inset.y, height) };
}

pub fn chaseClimbSpeed(dy: f32) f32 {
    const u = @abs(dy) / chase_climb_ease;
    return std.math.sign(dy) * chase_climb_speed * (1.0 - @exp(-u * @sqrt(u)));
}

pub fn laneUnitPx(height: f32, lane_z: f32) f32 {
    return height * 0.5 / @tan(cam_fov_y * 0.5) / @max(cam_z - lane_z, 1.0);
}

pub fn insideBand(v: f32, inset: f32, size: f32) f32 {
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

pub fn premul(c: Color) Color {
    return .{ .r = c.r * c.a, .g = c.g * c.a, .b = c.b * c.a, .a = c.a };
}

pub const SharkModel = models_impl.SharkModel;
pub const JawRig = models_impl.JawRig;
pub const loadSharkModelPacked = models_impl.loadSharkModelPacked;
pub const loadSharkModelBytes = models_impl.loadSharkModelBytes;
pub const freeSharkModel = models_impl.freeSharkModel;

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
    stroke_phase: f32 = 0,
    turn_blend: f32 = 0,
    spine_bend: f32 = 0,
    spine_pitch: f32 = 0,
    fast_blend: f32 = 0,
    idle_blend: f32 = 0,
    mouth: f32 = 0,
    orbit_dir: f32 = 1,
    chase_cx: f32 = 0,
    chase_cy: f32 = 0,
    chase_engaged: bool = false,
    bank: f32 = 0,
    target_x: f32 = 0,
    target_y: f32 = 0,
    target_dz: f32 = 0,
    target_timer: f32 = 0,
    follow_mix: f32 = 0,
    leaving: bool = false,
    follow_x: f32 = 0,
    follow_y: f32 = 0,
    follow_dz: f32 = 0,
    turn_avg: f32 = 0,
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
    rest_dist: f32 = 14,
    color: Color = .{ .r = 1, .g = 1, .b = 1, .a = 0.4 },
    fish: [fish_per_school]Fish = undefined,
};

pub const Kelp = struct {
    side: f32 = 0,
    dist: f32 = 8,
    height: f32 = 3,
    width: f32 = 0.08,
    sway: f32 = 0.18,
    phase: f32 = 0,
    speed: f32 = 1,
    alpha: f32 = 0.3,
    tint_hex: u32 = 0x0C486E,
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

pub const WaterSim = water_sim.WaterSim;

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

pub const Pan = struct {
    at: f32 = 0,
    from: f32 = 0,
    to: f32 = 0,
    elapsed: f32 = 0,
    moving: bool = false,
};

pub fn panSpan(width: f32, height: f32) f32 {
    return 2.0 * composer_rest_dist * @tan(cam_fov_y * 0.5) * width / @max(height, 1.0);
}

pub const IntroPhase = enum { loading, waiting, launch, settled };

pub const Intro = struct {
    phase: IntroPhase = .loading,
    elapsed: f32 = 0,
    reveal_pending: bool = false,
    gpu: bool = false,
    awake: bool = false,
};

pub const IntroParticle = struct {
    x: f32 = 0,
    y: f32 = 0,
    d: f32 = 1,
    r: f32 = 0.03,
    alpha: f32 = 0.5,
    drift_x: f32 = 0,
    drift_y: f32 = 0,
};

pub const ViewRemap = struct {
    k: f32,
    from_x: f32,
    from_y: f32,
    to_x: f32,
    to_y: f32,

    pub fn x(m: ViewRemap, v: f32) f32 {
        return m.to_x + (v - m.from_x) * m.k;
    }

    pub fn y(m: ViewRemap, v: f32) f32 {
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
    input_rows: ?Rows = null,
    intro: Intro = .{},
    hold_intro: bool = false,
    took_launcher_sharks: bool = false,
    intro_particles: [intro_particle_count]IntroParticle = [_]IntroParticle{.{}} ** intro_particle_count,
    silhouettes: [shark_count]SilhouetteImage = [_]SilhouetteImage{.{}} ** shark_count,

    pub const rand = setup.rand;
    pub const range = setup.range;
    pub const seedRng = setup.seedRng;
    pub const pickSlotModel = setup.pickSlotModel;
    pub const pickBackgroundKind = setup.pickBackgroundKind;
    pub const pickSlotSize = setup.pickSlotSize;
    pub const pickSlotSpeed = setup.pickSlotSpeed;
    pub const init = setup.init;
    pub const seedKelp = setup.seedKelp;
    pub const deinit = setup.deinit;
    pub const takeLauncherSharks = setup.takeLauncherSharks;
    pub const resize = setup.resize;

    pub const exciteCurious = control.exciteCurious;
    pub const startTransition = control.startTransition;
    pub const isTransitionActive = control.isTransitionActive;
    pub const panTo = control.panTo;
    pub const jumpPan = control.jumpPan;
    pub const panShare = control.panShare;
    pub const panTarget = control.panTarget;
    pub const advancePan = control.advancePan;
    pub const shiftForPan = control.shiftForPan;
    pub const takeReveal = control.takeReveal;
    pub const pointerMoved = control.pointerMoved;
    pub const arcFits = control.arcFits;
    pub const pointerLeft = control.pointerLeft;
    pub const pointerDown = control.pointerDown;
    pub const update = control.update;
    pub const countOffscreenSharks = control.countOffscreenSharks;
    pub const minClearanceToOthers = control.minClearanceToOthers;
    pub const spawnOffscreenEntry = control.spawnOffscreenEntry;
    pub const updateSchool = control.updateSchool;

    pub const updateShark = swim.updateShark;
    pub const stepChase = swim.stepChase;
    pub const swimRows = swim.swimRows;
    pub const setForwardExitTarget = swim.setForwardExitTarget;
    pub const reenterToward = swim.reenterToward;
};

const moveToward = easing.moveToward;
const Ease = easing.Ease;

pub const PaintCamera = paint_impl.PaintCamera;
pub const paint = paint_impl.paint;
pub const paintFront = paint_impl.paintFront;
pub const composerScale = paint_impl.composerScale;
pub const paintComposerHaze = paint_impl.paintComposerHaze;
pub const View = paint_impl.View;

const SilhouetteImage = paint_sharks.SilhouetteImage;

pub const TransitionEvent = transition_impl.TransitionEvent;
pub const paintTransitionOverlay = transition_impl.paintTransitionOverlay;

test {
    _ = @import("ocean/tests_chase.zig");
    _ = @import("ocean/tests_scene.zig");
    _ = @import("ocean/tests_intro.zig");
    _ = @import("ui/slides/state.zig");
    _ = @import("ui/board/paths.zig");
    _ = @import("codex.zig");
    _ = @import("ui/codex_status.zig");
    _ = @import("ui/attachment_preview.zig");
    _ = @import("ui/chat_scroll.zig");
    _ = @import("ui/codex_deck_args.zig");
    _ = @import("ui/codex_deck_read.zig");
    _ = @import("ui/codex_deck_tools.zig");
    _ = @import("ui/codex_deck_view.zig");
    _ = @import("ui/codex_deck_elements.zig");
    _ = @import("ui/picture_cutout.zig");
    _ = @import("ui/picture_layer.zig");
    _ = @import("ui/codex_deck_host.zig");
    _ = @import("ui/chat_log.zig");
    _ = @import("ui/chat_steer.zig");
    _ = @import("ui/deck_share.zig");
    _ = @import("ui/slides/user_edits.zig");
    _ = @import("ui/chat_icons.zig");
    _ = @import("ui/chat_refs.zig");
    _ = @import("ui/chat_chip.zig");
    _ = @import("ui/chat.zig");
    _ = @import("ui/chat_list.zig");
    _ = @import("ui/chat_steps.zig");
    _ = @import("ui/chat_composer.zig");
    _ = @import("ui/drop_menu.zig");
    _ = @import("ui/agent_badge.zig");
    _ = @import("ui/chat_paste.zig");
    _ = @import("ui/chat_resize.zig");
    _ = @import("ui/panel_anim.zig");
    _ = @import("ui/back_fade.zig");
    _ = @import("ui/agent_actions.zig");
    _ = @import("ui/agent_questions.zig");
    _ = @import("ui/codex_pace.zig");
    _ = @import("ask.zig");
    _ = @import("mcp.zig");
    _ = @import("cmdc.zig");
    _ = @import("agy.zig");
}
