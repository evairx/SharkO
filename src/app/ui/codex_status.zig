const std = @import("std");
const motor = @import("motor");
const motion = @import("../motion.zig");
const ui = motor.ui;

pub const max_letters = 10;
pub const label_thinking = "Pensando";
pub const label_compacting = "Resumiendo";
pub const label_editing = "Editando";
pub const shimmer_period_s: f32 = 1.8;
pub const shimmer_low: f32 = 0.32;
pub const shimmer_band: f32 = 1.5;
pub const reveal_half_life_s: f32 = 0.09;
pub const reveal_min_rate: f32 = 55;

const status_color: u32 = 0xB8D9EE;
const elapsed_color: u32 = 0x5E86A3;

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

pub const Status = struct {
    a: std.mem.Allocator,
    letters: [max_letters]ui.Store([]const u8) = undefined,
    motion: [max_letters]ui.Store(ui.Motion) = undefined,
    elapsed: ui.Store([]const u8),
    elapsed_owned: ?[]u8 = null,
    elapsed_shown: i64 = -1,
    label_len: usize = 0,

    pub fn init(a: std.mem.Allocator) Status {
        var self = Status{ .a = a, .elapsed = ui.stores([]const u8, a, "") };
        for (&self.letters) |*l| l.* = ui.stores([]const u8, a, "");
        for (&self.motion) |*m| m.* = ui.stores(ui.Motion, a, .{});
        return self;
    }

    pub fn deinit(self: *Status) void {
        for (&self.letters) |*l| l.deinit();
        for (&self.motion) |*m| m.deinit();
        self.elapsed.deinit();
        if (self.elapsed_owned) |e| self.a.free(e);
        self.elapsed_owned = null;
    }

    pub fn setLabel(self: *Status, label: []const u8) void {
        self.label_len = @min(label.len, max_letters);
        for (&self.letters, 0..) |*l, i| l.set(if (i < self.label_len) label[i .. i + 1] else "");
    }

    pub fn animate(self: *Status, t_s: f32) void {
        for (self.motion[0..self.label_len], 0..) |*m, i| m.set(.{ .opacity = letterOpacity(i, self.label_len, t_s) });
    }

    pub fn setElapsed(self: *Status, seconds: i64) void {
        if (seconds == self.elapsed_shown) return;
        self.elapsed_shown = seconds;
        const text = if (seconds < 1) self.a.dupe(u8, "") catch return else std.fmt.allocPrint(self.a, "  {d} s", .{seconds}) catch return;
        self.elapsed.set(text);
        if (self.elapsed_owned) |old| self.a.free(old);
        self.elapsed_owned = text;
    }

    pub fn resetElapsed(self: *Status) void {
        self.elapsed_shown = -1;
        self.setElapsed(0);
    }
};

pub fn build(a: std.mem.Allocator, status: *Status, shown: *ui.Store(bool)) !*ui.Element {
    var parts: [max_letters + 1]*ui.Element = undefined;
    for (0..max_letters) |i| {
        const letter = try ui.textStore([]const u8, a, &status.letters[i], "", "");
        _ = letter.fontSize(15).fontWeight(700).colorHex(status_color).with(.{ .pointer = false });
        try ui.motionStore(a, letter, &status.motion[i]);
        parts[i] = letter;
    }
    const elapsed = try ui.textStore([]const u8, a, &status.elapsed, "", "");
    _ = elapsed.fontSize(13).colorHex(elapsed_color).with(.{ .pointer = false });
    parts[max_letters] = elapsed;
    const row = try ui.div(a);
    _ = row.py(4).flex().itemsCenter().with(.{ .pointer = false }).children(&parts);
    try ui.displayStore(a, row, shown, .flex, .none);
    return row;
}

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
