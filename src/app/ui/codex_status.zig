const std = @import("std");
const motion = @import("../motion.zig");

/// The longest status label kept, in bytes (a reasoning heading can be long).
pub const max_label = 72;
pub const label_thinking = "Pensando";
pub const label_working = "Trabajando";
/// After thinking, while the agent reads what it needs and lays out its
/// plan (developer, 2026-12-20).
pub const label_compacting = "Resumiendo";
pub const label_editing = "Editando";
/// While it reasons with the deck read and no plan yet (developer,
/// 2026-12-20: "Armando el plan", now only at that exact moment).
pub const label_planning = "Armando el plan";
/// While it reasons with a plan step at work: it designs that step.
pub const label_designing = "Diseñando";
/// While it writes its edits, which arrive all at once when done.
pub const label_composing = "Preparando los cambios";
/// "Diseñando: <step>", cut to what a label holds.
pub fn designing(buf: *[max_label]u8, step: []const u8) []const u8 {
    const head = label_designing ++ ": ";
    if (step.len == 0) return label_designing;
    const n = utf8Floor(step, @min(step.len, max_label - head.len));
    @memcpy(buf[0..head.len], head);
    @memcpy(buf[head.len .. head.len + n], step[0..n]);
    return buf[0 .. head.len + n];
}

/// How long a new label takes to come in over the one before.
pub const label_fade_ns: i64 = 320 * std.time.ns_per_ms;
pub const label_asking = "Esperando tu respuesta";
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

/// What the chat shows while the agent works: a label whose letters shimmer
/// ("Pensando", "Armando el plan", "Editando" or the heading of its
/// reasoning). A new label comes in over the one before (`blend`). Plain
/// data, painted by `chat_list.zig`.
pub const Status = struct {
    buf: [max_label]u8 = undefined,
    len: usize = 0,
    prev: [max_label]u8 = undefined,
    prev_len: usize = 0,
    changed_ns: i64 = 0,

    pub fn setLabel(self: *Status, label: []const u8, now_ns: i64) void {
        const n = utf8Floor(label, @min(label.len, max_label));
        if (n == self.len and std.mem.eql(u8, self.buf[0..n], label[0..n])) return;
        const old = self.text();
        @memcpy(self.prev[0..old.len], old);
        self.prev_len = old.len;
        @memcpy(self.buf[0..n], label[0..n]);
        self.len = n;
        self.changed_ns = now_ns;
    }

    pub fn text(self: *const Status) []const u8 {
        if (self.len == 0) return label_thinking;
        return self.buf[0..self.len];
    }

    /// Shows the label at once, with nothing coming in (the status was
    /// hidden, so there is no label on screen to move away from).
    pub fn settle(self: *Status) void {
        self.prev_len = 0;
    }

    /// The label it came from, while the new one comes in.
    pub fn previous(self: *const Status) []const u8 {
        return self.prev[0..self.prev_len];
    }

    /// How far the new label has come in over the previous one, 0..1, eased.
    pub fn blend(self: *const Status, now_ns: i64) f32 {
        if (self.prev_len == 0) return 1;
        const t: f32 = @floatCast(@as(f64, @floatFromInt(@max(now_ns - self.changed_ns, 0))) / @as(f64, @floatFromInt(label_fade_ns)));
        return motion.ease(.power3_out, std.math.clamp(t, 0, 1));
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

test "the status keeps whole characters and falls back to thinking" {
    var st = Status{};
    try testing.expectEqualStrings(label_thinking, st.text());
    st.setLabel("Editando", 0);
    try testing.expectEqualStrings("Editando", st.text());
    const long = "ñ" ** 40;
    st.setLabel(long, 0);
    try testing.expect(st.text().len <= max_label);
    try testing.expect(std.unicode.utf8ValidateSlice(st.text()));
}

test "a new label comes in over the one before" {
    var st = Status{};
    st.setLabel("Pensando", 0);
    const ms = std.time.ns_per_ms;
    st.setLabel("Armando el plan", 1000 * ms);
    try testing.expectEqualStrings("Pensando", st.previous());
    try testing.expectEqual(@as(f32, 0), st.blend(1000 * ms));
    const mid = st.blend(1000 * ms + 100 * ms);
    try testing.expect(mid > 0 and mid < 1);
    try testing.expectEqual(@as(f32, 1), st.blend(1000 * ms + label_fade_ns));
    st.setLabel("Armando el plan", 5000 * ms);
    try testing.expectEqual(@as(f32, 1), st.blend(1000 * ms + label_fade_ns));
}

test "the designing label names the step and fits a label" {
    var buf: [max_label]u8 = undefined;
    try testing.expectEqualStrings("Diseñando: Portada", designing(&buf, "Portada"));
    try testing.expectEqualStrings(label_designing, designing(&buf, ""));
    const long = designing(&buf, "ñ" ** 60);
    try testing.expect(long.len <= max_label);
    try testing.expect(std.unicode.utf8ValidateSlice(long));
}
