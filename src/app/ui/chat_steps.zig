//! An agent's turn as a few tidy steps instead of one row per tool call
//! (developer, 2026-12-20: the chat looked noisy). Each note the agent
//! writes to the user heads a step, and the actions it took after that note
//! fold under it into one line ("12 acciones · 4 textos, 6 formas y 2
//! ajustes") that opens on a click. Actions with no note before them make a
//! step of their own, and the plan is a step too. `chat_list.zig` draws
//! them as a timeline; this file only groups and words them.

const std = @import("std");
const chat_log = @import("chat_log.zig");
const Step = chat_log.Step;
const ActionIcon = chat_log.ActionIcon;

/// Steps the chat leaves out: the agent's questions show in the question
/// card over the chat box, not as rows.
pub fn hidden(st: *const Step) bool {
    return st.kind == .action and st.icon == .ask;
}

pub const Group = struct {
    /// The note or plan that heads the group (null: actions alone).
    head: ?u16 = null,
    /// First and one past the last step of the group (hidden ones included).
    start: u16 = 0,
    end: u16 = 0,
    /// Actions shown in the group, how many failed, whether one still runs.
    actions: u16 = 0,
    failed: u16 = 0,
    running: bool = false,
    first_action: ?u16 = null,
    last_action: ?u16 = null,

    /// The step that keeps the group's open state.
    pub fn key(self: Group) u16 {
        return self.head orelse self.first_action orelse self.start;
    }

    pub fn isPlan(self: Group, steps: []const Step) bool {
        const h = self.head orelse return false;
        return steps[h].kind == .plan;
    }

    /// A group of two or more actions folds them behind one line.
    pub fn folds(self: Group) bool {
        return self.actions >= 2;
    }
};

/// Groups the turn's steps, in order, into `out` (as many as fit).
pub fn group(steps: []const Step, out: []Group) []Group {
    var n: usize = 0;
    // The current group takes actions (a plan does not: actions after it
    // start a group of their own).
    var open = false;
    for (steps, 0..) |*st, i| {
        if (hidden(st)) {
            if (n > 0) out[n - 1].end = @intCast(i + 1);
            continue;
        }
        const idx: u16 = @intCast(i);
        switch (st.kind) {
            .note, .plan => {
                if (n == out.len) break;
                out[n] = .{ .head = idx, .start = idx, .end = idx + 1 };
                n += 1;
                open = st.kind == .note;
            },
            .action => {
                if (!open) {
                    if (n == out.len) break;
                    out[n] = .{ .start = idx, .end = idx + 1 };
                    n += 1;
                    open = true;
                }
                const g = &out[n - 1];
                g.end = idx + 1;
                g.actions += 1;
                if (st.state == .failed) g.failed += 1;
                if (st.state == .running) g.running = true;
                if (g.first_action == null) g.first_action = idx;
                g.last_action = idx;
            },
        }
    }
    return out[0..n];
}

/// The plan item a note written now belongs to: the one at work, else the
/// last one done, else the first. Null while the turn has no plan (its
/// words then open the turn).
pub fn planItemNow(steps: []const Step) ?u8 {
    var i = steps.len;
    while (i > 0) {
        i -= 1;
        const st = &steps[i];
        if (st.kind != .plan or st.items.items.len == 0) continue;
        var done: ?u8 = null;
        for (st.items.items, 0..) |it, k| {
            const at: u8 = @intCast(k);
            if (it.status == .in_progress) return at;
            if (it.status == .completed) done = at;
        }
        return done orelse 0;
    }
    return null;
}

const Noun = struct { one: []const u8, many: []const u8 };

const Kind = enum(u8) { text, shape, vector, photo, slide, background, edit, delete, read, move, duplicate, other };
const kind_count = @typeInfo(Kind).@"enum".fields.len;

fn kindOf(icon: ActionIcon) Kind {
    return switch (icon) {
        .text => .text,
        .shape => .shape,
        .vector => .vector,
        .photo => .photo,
        .slide => .slide,
        .background => .background,
        .edit => .edit,
        .delete => .delete,
        .read => .read,
        .order, .move => .move,
        .duplicate => .duplicate,
        .ask, .other => .other,
    };
}

fn noun(k: Kind) Noun {
    return switch (k) {
        .text => .{ .one = "texto", .many = "textos" },
        .shape => .{ .one = "forma", .many = "formas" },
        .vector => .{ .one = "ícono", .many = "íconos" },
        .photo => .{ .one = "imagen", .many = "imágenes" },
        .slide => .{ .one = "diapositiva", .many = "diapositivas" },
        .background => .{ .one = "fondo", .many = "fondos" },
        .edit => .{ .one = "ajuste", .many = "ajustes" },
        .delete => .{ .one = "borrado", .many = "borrados" },
        .read => .{ .one = "revisión", .many = "revisiones" },
        .move => .{ .one = "movimiento", .many = "movimientos" },
        .duplicate => .{ .one = "copia", .many = "copias" },
        .other => .{ .one = "acción", .many = "acciones" },
    };
}

/// "12 acciones · 6 formas, 4 textos y 2 ajustes" for the group's actions
/// (the three kinds it did most, most first; a tie goes to the kind it did
/// first), with " · 1 falló" when some failed.
pub fn summary(buf: []u8, steps: []const Step, g: Group) []const u8 {
    var counts = [_]u16{0} ** kind_count;
    var first = [_]u16{std.math.maxInt(u16)} ** kind_count;
    var i: usize = g.start;
    while (i < g.end) : (i += 1) {
        const st = &steps[i];
        if (st.kind != .action or hidden(st)) continue;
        const k = @intFromEnum(kindOf(st.icon));
        counts[k] += 1;
        if (first[k] == std.math.maxInt(u16)) first[k] = @intCast(i);
    }
    // The three biggest kinds.
    var pick: [3]usize = undefined;
    var picked: usize = 0;
    var kinds: usize = 0;
    for (counts) |c| {
        if (c > 0) kinds += 1;
    }
    while (picked < pick.len) {
        var best: ?usize = null;
        for (counts, 0..) |c, k| {
            if (c == 0) continue;
            var taken = false;
            for (pick[0..picked]) |p| taken = taken or p == k;
            if (taken) continue;
            if (best == null or c > counts[best.?] or (c == counts[best.?] and first[k] < first[best.?])) best = k;
        }
        pick[picked] = best orelse break;
        picked += 1;
    }
    var w = std.io.fixedBufferStream(buf);
    const out = w.writer();
    const total = g.actions;
    out.print("{d} {s}", .{ total, if (total == 1) "acción" else "acciones" }) catch return buf[0..w.pos];
    // One kind only, and it is the generic one: the count says it all.
    if (!(picked == 1 and pick[0] == @intFromEnum(Kind.other))) {
        out.writeAll(" · ") catch return buf[0..w.pos];
        for (pick[0..picked], 0..) |k, at| {
            if (at > 0) out.writeAll(if (at + 1 == picked and kinds <= picked) " y " else ", ") catch return buf[0..w.pos];
            const nn = noun(@enumFromInt(k));
            out.print("{d} {s}", .{ counts[k], if (counts[k] == 1) nn.one else nn.many }) catch return buf[0..w.pos];
        }
        if (kinds > picked) out.writeAll(" y más") catch return buf[0..w.pos];
    }
    if (g.failed > 0) out.print(" · {d} {s}", .{ g.failed, if (g.failed == 1) "falló" else "fallaron" }) catch {};
    return buf[0..w.pos];
}

/// How many groups show at once while a turn is long; the ones before them
/// fold into "N pasos anteriores".
pub const keep_groups = 3;

/// How many of `count` groups fold behind "N pasos anteriores".
pub fn olderCount(count: usize) usize {
    return if (count > keep_groups + 1) count - keep_groups else 0;
}

/// "5 pasos" / "1 paso": a finished turn folds all its steps behind this.
pub fn stepsLabel(buf: []u8, n: usize) []const u8 {
    return std.fmt.bufPrint(buf, "{d} {s}", .{ n, if (n == 1) "paso" else "pasos" }) catch "Pasos";
}

/// "13 pasos anteriores" / "1 paso anterior".
pub fn olderLabel(buf: []u8, n: usize) []const u8 {
    return std.fmt.bufPrint(buf, "{d} {s}", .{ n, if (n == 1) "paso anterior" else "pasos anteriores" }) catch "Pasos anteriores";
}

const testing = std.testing;

fn testSteps(a: std.mem.Allocator, spec: []const u8) !std.ArrayListUnmanaged(Step) {
    var list: std.ArrayListUnmanaged(Step) = .{};
    for (spec) |c| {
        const st: Step = switch (c) {
            'n' => .{ .kind = .note },
            'p' => .{ .kind = .plan },
            't' => .{ .kind = .action, .icon = .text },
            's' => .{ .kind = .action, .icon = .shape },
            'e' => .{ .kind = .action, .icon = .edit },
            'r' => .{ .kind = .action, .icon = .read },
            'o' => .{ .kind = .action, .icon = .other },
            'x' => .{ .kind = .action, .icon = .text, .state = .failed },
            'q' => .{ .kind = .action, .icon = .ask },
            'w' => .{ .kind = .action, .icon = .shape, .state = .running },
            else => unreachable,
        };
        try list.append(a, st);
    }
    return list;
}

test "each note heads the actions after it; actions before any note make a step" {
    const a = testing.allocator;
    var steps = try testSteps(a, "rrnttsnsepte");
    defer steps.deinit(a);
    var buf: [16]Group = undefined;
    const gs = group(steps.items, &buf);
    try testing.expectEqual(@as(usize, 5), gs.len);
    try testing.expectEqual(@as(?u16, null), gs[0].head);
    try testing.expectEqual(@as(u16, 2), gs[0].actions);
    try testing.expectEqual(@as(?u16, 2), gs[1].head);
    try testing.expectEqual(@as(u16, 3), gs[1].actions);
    try testing.expectEqual(@as(u16, 2), gs[2].actions);
    // A plan stands alone; the actions after it make a group of their own.
    try testing.expect(gs[3].isPlan(steps.items));
    try testing.expectEqual(@as(u16, 0), gs[3].actions);
    try testing.expectEqual(@as(u16, 2), gs[4].actions);
    try testing.expectEqual(@as(?u16, null), gs[4].head);
}

test "questions stay out of the steps and a running action marks its group" {
    const a = testing.allocator;
    var steps = try testSteps(a, "ntqw");
    defer steps.deinit(a);
    var buf: [4]Group = undefined;
    const gs = group(steps.items, &buf);
    try testing.expectEqual(@as(usize, 1), gs.len);
    try testing.expectEqual(@as(u16, 2), gs[0].actions);
    try testing.expect(gs[0].running);
    try testing.expectEqual(@as(?u16, 3), gs[0].last_action);
    try testing.expectEqual(@as(u16, 4), gs[0].end);
}

test "the folded line counts the actions by kind, biggest three in order" {
    const a = testing.allocator;
    var buf: [128]u8 = undefined;
    var gb: [4]Group = undefined;

    var one = try testSteps(a, "ntttsssse");
    defer one.deinit(a);
    const g1 = group(one.items, &gb)[0];
    try testing.expectEqualStrings("8 acciones · 4 formas, 3 textos y 1 ajuste", summary(&buf, one.items, g1));

    var many = try testSteps(a, "nttssreeo");
    defer many.deinit(a);
    const g2 = group(many.items, &gb)[0];
    try testing.expectEqualStrings("8 acciones · 2 textos, 2 formas, 2 ajustes y más", summary(&buf, many.items, g2));

    var failed = try testSteps(a, "ntx");
    defer failed.deinit(a);
    const g3 = group(failed.items, &gb)[0];
    try testing.expectEqualStrings("2 acciones · 2 textos · 1 falló", summary(&buf, failed.items, g3));

    var other = try testSteps(a, "noo");
    defer other.deinit(a);
    const g4 = group(other.items, &gb)[0];
    try testing.expectEqualStrings("2 acciones", summary(&buf, other.items, g4));
}

test "a note belongs to the plan item at work, else the last one done, else the first" {
    const a = testing.allocator;
    var steps = try testSteps(a, "np");
    defer {
        for (steps.items) |*st| st.deinit(a);
        steps.deinit(a);
    }
    try testing.expectEqual(@as(?u8, null), planItemNow(steps.items[0..1]));
    const plan = &steps.items[1];
    plan.setPlan(a, &.{ .{ .status = .completed, .text = "Portada" }, .{ .status = .in_progress, .text = "Servicios" }, .{ .status = .pending, .text = "Cierre" } });
    try testing.expectEqual(@as(?u8, 1), planItemNow(steps.items));
    plan.setPlan(a, &.{ .{ .status = .completed, .text = "Portada" }, .{ .status = .completed, .text = "Servicios" }, .{ .status = .pending, .text = "Cierre" } });
    try testing.expectEqual(@as(?u8, 1), planItemNow(steps.items));
    plan.setPlan(a, &.{ .{ .status = .pending, .text = "Portada" }, .{ .status = .pending, .text = "Cierre" } });
    try testing.expectEqual(@as(?u8, 0), planItemNow(steps.items));
}

test "long turns fold their older steps and keep the last three" {
    try testing.expectEqual(@as(usize, 0), olderCount(4));
    try testing.expectEqual(@as(usize, 2), olderCount(5));
    try testing.expectEqual(@as(usize, 13), olderCount(16));
    var buf: [40]u8 = undefined;
    try testing.expectEqualStrings("13 pasos anteriores", olderLabel(&buf, 13));
    try testing.expectEqualStrings("1 paso anterior", olderLabel(&buf, 1));
    try testing.expectEqualStrings("5 pasos", stepsLabel(&buf, 5));
    try testing.expectEqualStrings("1 paso", stepsLabel(&buf, 1));
}
