const std = @import("std");
const motion = @import("../motion.zig");

pub const max_letters = 10;
pub const label_thinking = "Pensando";
pub const label_compacting = "Resumiendo";
pub const label_editing = "Editando";
pub const shimmer_period_s: f32 = 1.8;
pub const shimmer_low: f32 = 0.32;
pub const shimmer_band: f32 = 1.5;
pub const reveal_half_life_s: f32 = 0.09;
pub const reveal_min_rate: f32 = 55;

pub const status_color: u32 = 0xFFB8D9EE;
pub const elapsed_color: u32 = 0xFF5E86A3;

pub fn letterOpacity(i: usize, n: usize, t_s: f32) f32 {
    if (n == 0) return 1;
    const phase = @mod(t_s, shimmer_period_s) / shimmer_period_s;
    const travel = @as(f32, @floatFromInt(n - 1)) + 4 * shimmer_band;
    const pos = -2 * shimmer_band + travel * motion.ease(.power2_in_out, phase);
    const d = @as(f32, @floatFromInt(i)) - pos;
    const glow = @exp(-(d * d) / (2 * shimmer_band * shimmer_band));
    return shimmer_low + (1 - shimmer_low) * glow;
}

pub fn revealStep(shown: f32, target: f32, dt: f32) f32 {
    if (shown >= target) return target;
    const eased = motion.damp(shown, target, reveal_half_life_s, dt);
    return @min(target, @max(eased, shown + reveal_min_rate * dt));
}

pub fn utf8Floor(text: []const u8, n: usize) usize {
    var end = @min(n, text.len);
    while (end > 0 and end < text.len and (text[end] & 0xC0) == 0x80) end -= 1;
    return end;
}

/// What the chat shows while Codex works: a label whose letters shimmer and
/// the seconds since it started. Plain data, painted by `chat_list.zig`.
pub const Status = struct {
    label: []const u8 = label_thinking,

    pub fn setLabel(self: *Status, label: []const u8) void {
        self.label = label[0..@min(label.len, max_letters)];
    }
};

const testing = std.testing;

test "the shimmer band sweeps across the letters" {
    const n = label_thinking.len;
    try testing.expect(letterOpacity(0, n, 0) < 0.5);
    var brightest: usize = 0;
    var best: f32 = 0;
    for (0..n) |i| {
        const o = letterOpacity(i, n, shimmer_period_s * 0.5);
        try testing.expect(o >= shimmer_low and o <= 1);
        if (o > best) {
            best = o;
            brightest = i;
        }
    }
    try testing.expect(brightest > 1 and brightest < n - 2);
    try testing.expectApproxEqAbs(letterOpacity(3, n, 0.2), letterOpacity(3, n, 0.2 + shimmer_period_s), 0.0001);
}

test "the reveal catches up smoothly and never passes the text" {
    var shown: f32 = 0;
    var frames: usize = 0;
    while (shown < 400 and frames < 600) : (frames += 1) {
        const next = revealStep(shown, 400, 1.0 / 120.0);
        try testing.expect(next > shown and next <= 400);
        shown = next;
    }
    try testing.expectEqual(@as(f32, 400), shown);
    try testing.expect(frames < 240);
    try testing.expectEqual(@as(f32, 10), revealStep(10, 10, 0.016));
}

test "the reveal never cuts a character in half" {
    const text = "añb";
    try testing.expectEqual(@as(usize, 1), utf8Floor(text, 2));
    try testing.expectEqual(@as(usize, 3), utf8Floor(text, 3));
    try testing.expectEqual(@as(usize, 4), utf8Floor(text, 9));
}
