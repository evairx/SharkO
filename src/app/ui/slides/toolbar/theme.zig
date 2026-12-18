pub const surface: u32 = 0xFF051525;
pub const raised: u32 = 0xFF0F3150;
pub const hover: u32 = 0xFF0B2740;
pub const active: u32 = 0xFF134A72;
pub const fg: u32 = 0xFFF2FAFF;
pub const text: u32 = 0xFFE8F4FA;
pub const text_dim: u32 = 0xFFD6EAF6;
pub const icon: u32 = 0xFFB9DCF3;
pub const label: u32 = 0xFF9CC3DD;
pub const muted: u32 = 0xFF7FA6C2;
pub const subtle: u32 = 0xFF8DB2CC;
pub const dim: u32 = 0xFF6F8CA3;
pub const soft: u32 = 0xFFA9C2D4;
pub const accent: u32 = 0xFF0066FF;
pub const select: u32 = 0xFF2B9AE0;
pub const danger: u32 = 0xFFC2414B;
pub const amber: u32 = 0xFFF59E0B;
pub const snap: u32 = 0xFFEC4899;
pub const ice: u32 = 0x00D6EEFF;

pub fn fgA(pct: u32) u32 {
    return ((pct * 255 / 100) << 24) | ice;
}

pub fn withAlpha(c: u32, a: f32) u32 {
    const base: f32 = @floatFromInt(c >> 24);
    const v: u32 = @intFromFloat(@round(@min(@max(base * a, 0), 255)));
    return (v << 24) | (c & 0x00FFFFFF);
}

pub const Shadow = struct {
    y: f32,
    blur: f32,
    color: u32,
    ring: u32,
};

pub const shadow_bar: Shadow = .{ .y = 10, .blur = 28, .color = 0x73000308, .ring = 0x244FB3E8 };
pub const shadow_pop: Shadow = .{ .y = 14, .blur = 32, .color = 0x94000308, .ring = 0x244FB3E8 };
pub const shadow_menu: Shadow = .{ .y = 12, .blur = 28, .color = 0x9E000308, .ring = 0x2A4FB3E8 };
pub const shadow_tip: Shadow = .{ .y = 8, .blur = 20, .color = 0x73000308, .ring = 0x2A4FB3E8 };

pub const btn: f32 = 28;
pub const gap: f32 = 6;
pub const pad_x: f32 = 16;
pub const pad_y: f32 = 6;
pub const bar_h: f32 = btn + 2 * pad_y;
pub const bar_radius: f32 = 12;
pub const btn_radius: f32 = 5;
pub const icon_size: f32 = 18;
pub const edge: f32 = 16;
pub const sep_w: f32 = 3;
pub const swatch: f32 = 20;
pub const swatch_w: f32 = swatch + 8;
pub const step_w: f32 = 20;
pub const num_w: f32 = 28;
pub const field_icon_w: f32 = icon_size + 5;
pub const more_w: f32 = 34;
pub const prev_w: f32 = 24;
pub const font_name_max: f32 = 112;
