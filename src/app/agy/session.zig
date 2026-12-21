const std = @import("std");
const rpc = @import("rpc.zig");

/// Always Gemini Helium with the deepest reasoning the CLI offers (developer,
/// 2026-12-21): Max when there is one, else Extra (xhigh), else the last,
/// highest level of the list.
pub const model_word = "helium";
pub const model_label = "Gemini Helium";
pub const effort_label = "el máximo que ofrece la CLI (Max, Extra o xhigh)";

const Level = struct { word: []const u8, rank: u8 };

/// Effort words, deepest first; a name gets the rank of its deepest word.
const levels = [_]Level{
    .{ .word = "max", .rank = 6 },
    .{ .word = "xhigh", .rank = 5 },
    .{ .word = "extra", .rank = 5 },
    .{ .word = "ultra", .rank = 5 },
    .{ .word = "high", .rank = 4 },
    .{ .word = "medium", .rank = 3 },
    .{ .word = "low", .rank = 2 },
    .{ .word = "minimal", .rank = 1 },
};

pub fn effortRank(text: []const u8) u8 {
    var best: u8 = 0;
    for (levels) |level| {
        if (level.rank > best and contains(text, level.word)) best = level.rank;
    }
    return best;
}

/// One value to set on a session option (session/set_config_option).
pub const Choice = struct {
    config_id: []const u8,
    value: []const u8,
    name: []const u8,
};

/// The session's model option set to Gemini Helium: the variant with the
/// deepest effort in its name when the model list has effort variants, else
/// plain Helium. Null when the option is missing, has no Helium, or
/// already holds the pick.
pub fn pickModel(result: std.json.ObjectMap) ?Choice {
    const option = findOption(result, "model") orelse return null;
    var best: ?Choice = null;
    var best_rank: u8 = 0;
    var it = Values.init(option.values);
    while (it.next()) |value| {
        const rank = modelRank(value.value, value.name);
        if (rank > best_rank) {
            best_rank = rank;
            best = .{ .config_id = option.id, .value = value.value, .name = value.name };
        }
    }
    const pick = best orelse return null;
    if (option.current) |current| {
        if (std.mem.eql(u8, current, pick.value)) return null;
    }
    return pick;
}

/// The session's reasoning option set to its deepest level: the value whose
/// name ranks highest, or the last one when no name says its depth. Null
/// when the model has no such option or it already holds it.
pub fn pickEffort(result: std.json.ObjectMap) ?Choice {
    const option = findOption(result, "thought_level") orelse return null;
    var best: ?Choice = null;
    var best_rank: u8 = 0;
    var last: ?Choice = null;
    var it = Values.init(option.values);
    while (it.next()) |value| {
        const choice = Choice{ .config_id = option.id, .value = value.value, .name = value.name };
        last = choice;
        const rank = @max(effortRank(value.value), effortRank(value.name));
        if (rank > best_rank) {
            best_rank = rank;
            best = choice;
        }
    }
    const pick = best orelse last orelse return null;
    if (option.current) |current| {
        if (std.mem.eql(u8, current, pick.value)) return null;
    }
    return pick;
}

/// The model of the older ACP model list (models.availableModels), for
/// session/set_model when the agent has no model option.
pub fn pickLegacyModel(result: std.json.ObjectMap) ?Choice {
    const models = rpc.childObject(result, "models") orelse return null;
    const current = rpc.textOf(models, "currentModelId");
    var best: ?Choice = null;
    var best_rank: u8 = 0;
    for (rpc.arrayOf(models, "availableModels")) |item| {
        const model = rpc.objectOf(item) orelse continue;
        const id = rpc.textOf(model, "modelId") orelse continue;
        const name = rpc.textOf(model, "name") orelse id;
        const rank = modelRank(id, name);
        if (rank > best_rank) {
            best_rank = rank;
            best = .{ .config_id = "", .value = id, .name = name };
        }
    }
    const pick = best orelse return null;
    if (current) |id| {
        if (std.mem.eql(u8, id, pick.value)) return null;
    }
    return pick;
}

/// The name of the model a session answer says it runs on, from the model
/// option or the older model list. Null when it does not say.
pub fn currentName(result: std.json.ObjectMap) ?[]const u8 {
    if (findOption(result, "model")) |option| {
        const current = option.current orelse return null;
        var it = Values.init(option.values);
        while (it.next()) |value| {
            if (std.mem.eql(u8, value.value, current)) return value.name;
        }
        return null;
    }
    const models = rpc.childObject(result, "models") orelse return null;
    const current = rpc.textOf(models, "currentModelId") orelse return null;
    for (rpc.arrayOf(models, "availableModels")) |item| {
        const model = rpc.objectOf(item) orelse continue;
        const id = rpc.textOf(model, "modelId") orelse continue;
        if (std.mem.eql(u8, id, current)) return rpc.textOf(model, "name");
    }
    return null;
}

fn modelRank(value: []const u8, name: []const u8) u8 {
    const helium = contains(value, model_word) or contains(name, model_word);
    if (!helium) return 0;
    return 1 + @max(effortRank(value), effortRank(name));
}

fn contains(text: []const u8, word: []const u8) bool {
    return std.ascii.indexOfIgnoreCase(text, word) != null;
}

const Option = struct {
    id: []const u8,
    current: ?[]const u8,
    values: []const std.json.Value,
};

/// The session option with this id or category (ACP configOptions).
fn findOption(result: std.json.ObjectMap, key: []const u8) ?Option {
    for (rpc.arrayOf(result, "configOptions")) |item| {
        const option = rpc.objectOf(item) orelse continue;
        const id = rpc.textOf(option, "id") orelse continue;
        const category = rpc.textOf(option, "category") orelse "";
        if (!std.mem.eql(u8, id, key) and !std.mem.eql(u8, category, key)) continue;
        return .{
            .id = id,
            .current = rpc.textOf(option, "currentValue"),
            .values = rpc.arrayOf(option, "options"),
        };
    }
    return null;
}

const Value = struct {
    value: []const u8,
    name: []const u8,
};

/// The values of a select option, groups flattened.
const Values = struct {
    top: []const std.json.Value,
    at: usize = 0,
    group: []const std.json.Value = &.{},
    group_at: usize = 0,

    fn init(values: []const std.json.Value) Values {
        return .{ .top = values };
    }

    fn next(self: *Values) ?Value {
        while (true) {
            if (self.group_at < self.group.len) {
                const item = self.group[self.group_at];
                self.group_at += 1;
                if (valueOf(item)) |v| return v;
                continue;
            }
            if (self.at >= self.top.len) return null;
            const item = self.top[self.at];
            self.at += 1;
            if (valueOf(item)) |v| return v;
            const object = rpc.objectOf(item) orelse continue;
            self.group = rpc.arrayOf(object, "options");
            self.group_at = 0;
        }
    }
};

fn valueOf(item: std.json.Value) ?Value {
    const object = rpc.objectOf(item) orelse return null;
    const value = rpc.textOf(object, "value") orelse return null;
    return .{ .value = value, .name = rpc.textOf(object, "name") orelse value };
}

/// The params of session/set_config_option.
pub fn setOptionParams(a: std.mem.Allocator, session_id: []const u8, choice: Choice) ![]u8 {
    const wire = @import("../codex/wire.zig");
    var out: std.ArrayListUnmanaged(u8) = .{};
    errdefer out.deinit(a);
    try out.appendSlice(a, "{\"sessionId\":");
    try wire.writeJsonString(&out, a, session_id);
    try out.appendSlice(a, ",\"configId\":");
    try wire.writeJsonString(&out, a, choice.config_id);
    try out.appendSlice(a, ",\"value\":");
    try wire.writeJsonString(&out, a, choice.value);
    try out.append(a, '}');
    return out.toOwnedSlice(a);
}

pub fn setModelParams(a: std.mem.Allocator, session_id: []const u8, choice: Choice) ![]u8 {
    const wire = @import("../codex/wire.zig");
    var out: std.ArrayListUnmanaged(u8) = .{};
    errdefer out.deinit(a);
    try out.appendSlice(a, "{\"sessionId\":");
    try wire.writeJsonString(&out, a, session_id);
    try out.appendSlice(a, ",\"modelId\":");
    try wire.writeJsonString(&out, a, choice.value);
    try out.append(a, '}');
    return out.toOwnedSlice(a);
}

const sample =
    \\{"sessionId":"s1","configOptions":[
    \\{"id":"mode","name":"Mode","type":"select","currentValue":"default","options":[{"value":"default","name":"Default"}]},
    \\{"id":"model","name":"Model","category":"model","type":"select","currentValue":"gemini-3.6-flash-medium","options":[
    \\{"group":"gemini","name":"Gemini","options":[{"value":"gemini-3.6-flash-medium","name":"Gemini 3.6 Flash (Medium)"},{"value":"gemini-helium-high","name":"Gemini Helium (High)"},{"value":"gemini-helium-xhigh","name":"Gemini Helium (XHigh)"}]}]},
    \\{"id":"thought_level","name":"Thinking","category":"thought_level","type":"select","currentValue":"high","options":[{"value":"low","name":"Low"},{"value":"high","name":"High"},{"value":"extra","name":"Extra"}]}]}
;

test "the model option picks Gemini Helium with its deepest effort" {
    const a = std.testing.allocator;
    const parsed = try std.json.parseFromSlice(std.json.Value, a, sample, .{});
    defer parsed.deinit();
    const model = pickModel(parsed.value.object).?;
    try std.testing.expectEqualStrings("model", model.config_id);
    try std.testing.expectEqualStrings("gemini-helium-xhigh", model.value);
    const effort = pickEffort(parsed.value.object).?;
    try std.testing.expectEqualStrings("thought_level", effort.config_id);
    try std.testing.expectEqualStrings("extra", effort.value);
    const params = try setOptionParams(a, "s1", model);
    defer a.free(params);
    try std.testing.expectEqualStrings("{\"sessionId\":\"s1\",\"configId\":\"model\",\"value\":\"gemini-helium-xhigh\"}", params);
}

test "nothing is set when the session already runs the pick" {
    const a = std.testing.allocator;
    const json =
        \\{"configOptions":[{"id":"model","currentValue":"helium","options":[{"value":"helium","name":"Gemini Helium"},{"value":"neon","name":"Gemini Neon"}]},
        \\{"id":"thought_level","currentValue":"xhigh","options":[{"value":"high","name":"High"},{"value":"xhigh","name":"XHigh"}]}]}
    ;
    const parsed = try std.json.parseFromSlice(std.json.Value, a, json, .{});
    defer parsed.deinit();
    try std.testing.expect(pickModel(parsed.value.object) == null);
    try std.testing.expect(pickEffort(parsed.value.object) == null);
}

test "the deepest level wins: Max over Extra, else the last of the list" {
    const a = std.testing.allocator;
    const json =
        \\{"configOptions":[{"id":"model","currentValue":"x","options":[{"value":"gemini-helium-high","name":"Gemini Helium (High)"},{"value":"gemini-helium-max","name":"Gemini Helium (Max)"},{"value":"gemini-helium-xhigh","name":"Gemini Helium (Extra High)"}]},
        \\{"id":"thought_level","currentValue":"low","options":[{"value":"low","name":"Low"},{"value":"extra","name":"Extra"},{"value":"max","name":"Max"},{"value":"high","name":"High"}]}]}
    ;
    const parsed = try std.json.parseFromSlice(std.json.Value, a, json, .{});
    defer parsed.deinit();
    try std.testing.expectEqualStrings("gemini-helium-max", pickModel(parsed.value.object).?.value);
    try std.testing.expectEqualStrings("max", pickEffort(parsed.value.object).?.value);
    const unnamed =
        \\{"configOptions":[{"id":"thought_level","currentValue":"1","options":[{"value":"1","name":"1"},{"value":"2","name":"2"},{"value":"3","name":"3"}]}]}
    ;
    const plain = try std.json.parseFromSlice(std.json.Value, a, unnamed, .{});
    defer plain.deinit();
    try std.testing.expectEqualStrings("3", pickEffort(plain.value.object).?.value);
    try std.testing.expectEqual(@as(u8, 5), effortRank("Extra High"));
    try std.testing.expectEqual(@as(u8, 4), effortRank("high"));
}

test "the older model list is read too" {
    const a = std.testing.allocator;
    const json =
        \\{"models":{"currentModelId":"flash","availableModels":[{"modelId":"flash","name":"Gemini Flash"},{"modelId":"helium-x","name":"Gemini Helium (XHigh)"},{"modelId":"helium","name":"Gemini Helium"}]}}
    ;
    const parsed = try std.json.parseFromSlice(std.json.Value, a, json, .{});
    defer parsed.deinit();
    try std.testing.expectEqualStrings("helium-x", pickLegacyModel(parsed.value.object).?.value);
}

test "the session's own answer names the model it runs on" {
    const a = std.testing.allocator;
    const options = try std.json.parseFromSlice(std.json.Value, a,
        \\{"configOptions":[{"id":"model","currentValue":"flash","options":[{"value":"helium","name":"Gemini Helium (Max)"},{"value":"flash","name":"Gemini Flash"}]}]}
    , .{});
    defer options.deinit();
    try std.testing.expectEqualStrings("Gemini Flash", currentName(options.value.object).?);
    const legacy = try std.json.parseFromSlice(std.json.Value, a,
        \\{"models":{"currentModelId":"helium","availableModels":[{"modelId":"helium","name":"Gemini Helium"}]}}
    , .{});
    defer legacy.deinit();
    try std.testing.expectEqualStrings("Gemini Helium", currentName(legacy.value.object).?);
    const silent = try std.json.parseFromSlice(std.json.Value, a, "{\"sessionId\":\"s\"}", .{});
    defer silent.deinit();
    try std.testing.expect(currentName(silent.value.object) == null);
}
