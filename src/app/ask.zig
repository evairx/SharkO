//! Questions an agent puts to the user while it works, with options to pick
//! from, and the answers it gets back.
//!
//! The shape follows the Codex CLI's `request_user_input` tool
//! (codex-rs/protocol/src/request_user_input.rs and
//! codex-rs/core/src/tools/handlers/request_user_input_spec.rs in
//! https://github.com/openai/codex, Copyright 2025 OpenAI, Apache License
//! 2.0, see third_party/openai-codex/): one to three questions, each with an
//! id, a short header, the question and its options; the answer maps each
//! id to the picked option's label, or to "user_note: <text>" for an answer
//! the user typed. SharkO only asks: these are never permission prompts.
//!
//! Nothing here belongs to one agent. The agent's thread parses the tool's
//! arguments (`parse`), hands the request over with `Ask.submit` and waits;
//! the UI thread takes a copy (`Ask.take`), shows it above the message box
//! and answers with `Ask.complete`. Stopping the turn wakes the agent with
//! `Ask.abort`.

const std = @import("std");

/// Where the app puts the slide elements the user handed over with a
/// message (see ui/chat_refs.zig): a turn that has them never asks which
/// element is meant.
pub const selected_open_tag = "<selected_elements>";

pub const max_questions = 3;
pub const max_options = 6;

pub const Option = struct {
    label: []const u8,
    description: []const u8 = "",
    /// The agent marked it "(Recommended)": the label to show has the mark
    /// taken off and the option is highlighted.
    recommended: bool = false,
};

pub const Question = struct {
    id: []const u8,
    header: []const u8 = "",
    question: []const u8,
    options: []Option,
};

/// One request: its questions, with every string owned by `arena`.
pub const Request = struct {
    arena: std.heap.ArenaAllocator,
    questions: []Question,

    pub fn deinit(self: *Request) void {
        self.arena.deinit();
    }

    /// A copy with strings of its own (the UI keeps it after the agent's
    /// thread has moved on).
    pub fn clone(self: *const Request, a: std.mem.Allocator) !Request {
        var out = Request{ .arena = std.heap.ArenaAllocator.init(a), .questions = &.{} };
        errdefer out.arena.deinit();
        const ar = out.arena.allocator();
        const qs = try ar.alloc(Question, self.questions.len);
        for (self.questions, qs) |q, *d| {
            const opts = try ar.alloc(Option, q.options.len);
            for (q.options, opts) |o, *od| od.* = .{ .label = try ar.dupe(u8, o.label), .description = try ar.dupe(u8, o.description), .recommended = o.recommended };
            d.* = .{ .id = try ar.dupe(u8, q.id), .header = try ar.dupe(u8, q.header), .question = try ar.dupe(u8, q.question), .options = opts };
        }
        out.questions = qs;
        return out;
    }
};

pub const ParseError = error{ Invalid, OutOfMemory };

fn str(obj: std.json.ObjectMap, name: []const u8) ?[]const u8 {
    const v = obj.get(name) orelse return null;
    return switch (v) {
        .string => |s| std.mem.trim(u8, s, " \t\r\n"),
        else => null,
    };
}

/// The label without a trailing "(Recommended)" / "(Recomendada)" mark, and
/// whether it had one.
pub fn stripRecommended(label: []const u8) struct { text: []const u8, recommended: bool } {
    const t = std.mem.trimRight(u8, label, " ");
    if (t.len > 0 and t[t.len - 1] == ')') {
        if (std.mem.lastIndexOfScalar(u8, t, '(')) |open| {
            const inner = t[open + 1 .. t.len - 1];
            if (inner.len >= 5 and std.ascii.eqlIgnoreCase(inner[0..5], "recom")) {
                return .{ .text = std.mem.trimRight(u8, t[0..open], " "), .recommended = true };
            }
        }
    }
    return .{ .text = t, .recommended = false };
}

/// The tool's arguments ({"questions":[{id, header, question, options:
/// [{label, description}]}]}) as a request. Every question needs a question
/// and at least one option, as the Codex CLI requires.
pub fn parse(a: std.mem.Allocator, args: []const u8) ParseError!Request {
    var req = Request{ .arena = std.heap.ArenaAllocator.init(a), .questions = &.{} };
    errdefer req.arena.deinit();
    const ar = req.arena.allocator();
    const parsed = std.json.parseFromSliceLeaky(std.json.Value, ar, args, .{ .allocate = .alloc_always }) catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.Invalid,
    };
    const root = switch (parsed) {
        .object => |o| o,
        else => return error.Invalid,
    };
    const list = switch (root.get("questions") orelse return error.Invalid) {
        .array => |l| l.items,
        else => return error.Invalid,
    };
    if (list.len == 0) return error.Invalid;
    const n = @min(list.len, max_questions);
    const qs = try ar.alloc(Question, n);
    for (list[0..n], qs, 0..) |item, *q, qi| {
        const o = switch (item) {
            .object => |o| o,
            else => return error.Invalid,
        };
        const text = str(o, "question") orelse return error.Invalid;
        if (text.len == 0) return error.Invalid;
        const raw_opts = switch (o.get("options") orelse return error.Invalid) {
            .array => |l| l.items,
            else => return error.Invalid,
        };
        var opts = std.ArrayListUnmanaged(Option){};
        for (raw_opts) |ro| {
            if (opts.items.len == max_options) break;
            const oo = switch (ro) {
                .object => |x| x,
                .string => |s| {
                    const st = stripRecommended(std.mem.trim(u8, s, " \t\r\n"));
                    if (st.text.len > 0) try opts.append(ar, .{ .label = st.text, .recommended = st.recommended });
                    continue;
                },
                else => continue,
            };
            const label = str(oo, "label") orelse continue;
            const st = stripRecommended(label);
            if (st.text.len == 0) continue;
            try opts.append(ar, .{ .label = st.text, .description = str(oo, "description") orelse "", .recommended = st.recommended });
        }
        if (opts.items.len == 0) return error.Invalid;
        var id_buf: [16]u8 = undefined;
        const id = str(o, "id") orelse "";
        q.* = .{
            .id = if (id.len > 0) id else try ar.dupe(u8, std.fmt.bufPrint(&id_buf, "q{d}", .{qi + 1}) catch "q"),
            .header = str(o, "header") orelse "",
            .question = text,
            .options = opts.items,
        };
    }
    req.questions = qs;
    return req;
}

/// The user's answer to one question.
pub const Choice = union(enum) {
    skipped,
    /// Index into the question's options.
    option: usize,
    /// What the user typed instead of picking an option.
    text: []const u8,
};

/// What a typed answer means: a lone number that names an option ("2") is
/// that option; anything else is the user's own words.
pub fn choiceForText(q: *const Question, text: []const u8) Choice {
    const t = std.mem.trim(u8, text, " \t\r\n.");
    if (t.len == 0) return .skipped;
    if (std.fmt.parseInt(usize, t, 10)) |n| {
        if (n >= 1 and n <= q.options.len) return .{ .option = n - 1 };
    } else |_| {}
    return .{ .text = std.mem.trim(u8, text, " \t\r\n") };
}

fn writeJsonString(out: *std.ArrayListUnmanaged(u8), a: std.mem.Allocator, s: []const u8) !void {
    try std.json.stringify(s, .{}, out.writer(a));
}

/// The tool's result, as the Codex CLI sends it back:
/// {"answers":{"<id>":{"answers":["<label>" | "user_note: <text>"]}}};
/// a skipped question has an empty list.
pub fn answerJson(a: std.mem.Allocator, req: *const Request, choices: []const Choice) ![]u8 {
    var out = std.ArrayListUnmanaged(u8){};
    errdefer out.deinit(a);
    try out.appendSlice(a, "{\"answers\":{");
    for (req.questions, 0..) |*q, i| {
        if (i > 0) try out.append(a, ',');
        try writeJsonString(&out, a, q.id);
        try out.appendSlice(a, ":{\"answers\":[");
        const c: Choice = if (i < choices.len) choices[i] else .skipped;
        switch (c) {
            .skipped => {},
            .option => |k| if (k < q.options.len) try writeJsonString(&out, a, q.options[k].label),
            .text => |t| {
                const note = try std.mem.concat(a, u8, &.{ "user_note: ", t });
                defer a.free(note);
                try writeJsonString(&out, a, note);
            },
        }
        try out.appendSlice(a, "]}");
    }
    try out.appendSlice(a, "}}");
    return out.toOwnedSlice(a);
}

/// What the chat's row says once answered: the first question and its
/// answer ({"question":"…","answer":"…"} or {"question":"…","skipped":true}),
/// with how many questions there were.
pub fn summaryJson(a: std.mem.Allocator, req: *const Request, choices: []const Choice) ![]u8 {
    var out = std.ArrayListUnmanaged(u8){};
    errdefer out.deinit(a);
    const q = &req.questions[0];
    try out.appendSlice(a, "{\"question\":");
    try writeJsonString(&out, a, q.question);
    const c: Choice = if (choices.len > 0) choices[0] else .skipped;
    switch (c) {
        .skipped => try out.appendSlice(a, ",\"skipped\":true"),
        .option => |k| {
            try out.appendSlice(a, ",\"answer\":");
            try writeJsonString(&out, a, if (k < q.options.len) q.options[k].label else "");
        },
        .text => |t| {
            try out.appendSlice(a, ",\"answer\":");
            try writeJsonString(&out, a, t);
        },
    }
    try out.writer(a).print(",\"count\":{d}}}", .{req.questions.len});
    return out.toOwnedSlice(a);
}

pub const Error = error{Canceled};

/// What `Ask.submit` returns: the tool's result and the chat row's summary,
/// both owned by the allocator `complete` was given.
pub const Reply = struct {
    result: []u8,
    summary: []u8,

    pub fn deinit(self: Reply, a: std.mem.Allocator) void {
        a.free(self.result);
        a.free(self.summary);
    }
};

const Stage = enum { idle, pending, shown, done };

/// One question at a time between the agent's thread and the UI thread.
pub const Ask = struct {
    mutex: std.Thread.Mutex = .{},
    cond: std.Thread.Condition = .{},
    stage: Stage = .idle,
    aborted: bool = false,
    /// Raised by every request, so the UI never answers an old one.
    seq: u32 = 0,
    request: ?*const Request = null,
    reply: ?Reply = null,

    pub fn reset(self: *Ask) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        self.stage = .idle;
        self.aborted = false;
        self.request = null;
        self.reply = null;
    }

    pub fn abort(self: *Ask) void {
        self.mutex.lock();
        self.aborted = true;
        self.mutex.unlock();
        self.cond.broadcast();
    }

    /// Agent's thread: shows `req` and waits for the answer.
    pub fn submit(self: *Ask, req: *const Request) Error!Reply {
        self.mutex.lock();
        defer self.mutex.unlock();
        if (self.aborted) return error.Canceled;
        self.seq +%= 1;
        self.request = req;
        self.reply = null;
        self.stage = .pending;
        while (self.stage != .done and !self.aborted) self.cond.wait(&self.mutex);
        const reply = self.reply;
        self.stage = .idle;
        self.request = null;
        self.reply = null;
        return reply orelse error.Canceled;
    }

    pub const Taken = struct { seq: u32, request: Request };

    /// UI thread: a copy of the request waiting to be shown, once.
    pub fn take(self: *Ask, a: std.mem.Allocator) ?Taken {
        self.mutex.lock();
        defer self.mutex.unlock();
        if (self.stage != .pending or self.aborted) return null;
        const req = self.request orelse return null;
        const copy = req.clone(a) catch return null;
        self.stage = .shown;
        return .{ .seq = self.seq, .request = copy };
    }

    /// UI thread: the request `seq` still waits for its answer.
    pub fn open(self: *Ask, seq: u32) bool {
        self.mutex.lock();
        defer self.mutex.unlock();
        return self.stage == .shown and self.seq == seq and !self.aborted;
    }

    /// UI thread: answers request `seq`. False (and nothing taken) when it
    /// no longer waits.
    pub fn complete(self: *Ask, seq: u32, reply: Reply) bool {
        self.mutex.lock();
        defer self.mutex.unlock();
        if (self.stage != .shown or self.seq != seq or self.aborted) return false;
        self.reply = reply;
        self.stage = .done;
        self.cond.signal();
        return true;
    }

    pub fn waiting(self: *Ask) bool {
        self.mutex.lock();
        defer self.mutex.unlock();
        return self.stage == .pending or self.stage == .shown;
    }
};

const testing = std.testing;

const sample =
    \\{"questions":[{"id":"which_text","header":"Texto","question":"¿Qué texto cambio?","options":[
    \\{"label":"El título (Recommended)","description":"El texto grande de arriba."},
    \\{"label":"El subtítulo","description":"La línea bajo el título."}]},
    \\{"id":"tone","header":"Tono","question":"¿Qué tono?","options":["Formal","Cercano (Recomendado)"]}]}
;

test "the codex tool's arguments become questions with their options" {
    var req = try parse(testing.allocator, sample);
    defer req.deinit();
    try testing.expectEqual(@as(usize, 2), req.questions.len);
    const q = req.questions[0];
    try testing.expectEqualStrings("which_text", q.id);
    try testing.expectEqualStrings("Texto", q.header);
    try testing.expectEqualStrings("El título", q.options[0].label);
    try testing.expect(q.options[0].recommended);
    try testing.expect(!q.options[1].recommended);
    try testing.expectEqualStrings("La línea bajo el título.", q.options[1].description);
    try testing.expectEqualStrings("Cercano", req.questions[1].options[1].label);
    try testing.expect(req.questions[1].options[1].recommended);
}

test "a question without options or text is refused" {
    try testing.expectError(error.Invalid, parse(testing.allocator, "{\"questions\":[{\"id\":\"a\",\"question\":\"¿Sí?\",\"options\":[]}]}"));
    try testing.expectError(error.Invalid, parse(testing.allocator, "{\"questions\":[]}"));
    try testing.expectError(error.Invalid, parse(testing.allocator, "not json"));
    try testing.expectError(error.Invalid, parse(testing.allocator, "{\"questions\":[{\"options\":[\"a\"]}]}"));
}

test "answers go back as codex expects them" {
    var req = try parse(testing.allocator, sample);
    defer req.deinit();
    const a = testing.allocator;
    const json = try answerJson(a, &req, &.{ .{ .option = 0 }, .{ .text = "uno \"serio\"" } });
    defer a.free(json);
    try testing.expectEqualStrings("{\"answers\":{\"which_text\":{\"answers\":[\"El título\"]},\"tone\":{\"answers\":[\"user_note: uno \\\"serio\\\"\"]}}}", json);
    const skipped = try answerJson(a, &req, &.{.skipped});
    defer a.free(skipped);
    try testing.expectEqualStrings("{\"answers\":{\"which_text\":{\"answers\":[]},\"tone\":{\"answers\":[]}}}", skipped);
    const parsed = try std.json.parseFromSlice(std.json.Value, a, json, .{});
    parsed.deinit();
    const sum = try summaryJson(a, &req, &.{.{ .option = 1 }});
    defer a.free(sum);
    try testing.expectEqualStrings("{\"question\":\"¿Qué texto cambio?\",\"answer\":\"El subtítulo\",\"count\":2}", sum);
}

test "a typed number picks that option" {
    var req = try parse(testing.allocator, sample);
    defer req.deinit();
    const q = &req.questions[0];
    try testing.expectEqual(@as(usize, 1), choiceForText(q, " 2 ").option);
    try testing.expectEqualStrings("el de abajo", choiceForText(q, "el de abajo").text);
    try testing.expectEqualStrings("7", choiceForText(q, "7").text);
    try testing.expect(choiceForText(q, "  ") == .skipped);
}

const Worker = struct {
    ask: *Ask,
    req: *const Request,
    outcome: ?Error!Reply = null,

    fn run(self: *Worker) void {
        self.outcome = self.ask.submit(self.req);
    }
};

test "the ui answers the question the agent waits on" {
    const a = testing.allocator;
    var req = try parse(a, sample);
    defer req.deinit();
    var ask = Ask{};
    var worker = Worker{ .ask = &ask, .req = &req };
    const thread = try std.Thread.spawn(.{}, Worker.run, .{&worker});
    var taken: ?Ask.Taken = null;
    while (taken == null) {
        taken = ask.take(a);
        if (taken == null) std.time.sleep(std.time.ns_per_ms);
    }
    defer taken.?.request.deinit();
    try testing.expect(ask.take(a) == null);
    try testing.expect(ask.open(taken.?.seq));
    try testing.expectEqualStrings("¿Qué tono?", taken.?.request.questions[1].question);
    try testing.expect(!ask.complete(taken.?.seq +% 1, .{ .result = &.{}, .summary = &.{} }));
    const reply = Reply{ .result = try a.dupe(u8, "{}"), .summary = try a.dupe(u8, "{}") };
    try testing.expect(ask.complete(taken.?.seq, reply));
    thread.join();
    const got = try worker.outcome.?;
    got.deinit(a);
    try testing.expect(!ask.open(taken.?.seq));
}

test "stopping the turn wakes the agent and closes the question" {
    const a = testing.allocator;
    var req = try parse(a, sample);
    defer req.deinit();
    var ask = Ask{};
    var worker = Worker{ .ask = &ask, .req = &req };
    const thread = try std.Thread.spawn(.{}, Worker.run, .{&worker});
    while (!ask.waiting()) std.time.sleep(std.time.ns_per_ms);
    var taken = ask.take(a).?;
    defer taken.request.deinit();
    ask.abort();
    thread.join();
    try testing.expectError(error.Canceled, worker.outcome.?);
    try testing.expect(!ask.open(taken.seq));
    try testing.expectError(error.Canceled, ask.submit(&req));
    ask.reset();
    try testing.expect(!ask.aborted);
}
