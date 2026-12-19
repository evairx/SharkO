const std = @import("std");

pub const max_output_tokens_for_summary: u64 = 20_000;
pub const autocompact_buffer_tokens: u64 = 30_000;
pub const autocompact_floor_buffer_tokens: u64 = 13_000;
pub const min_turns_between_autocompacts: u32 = 2;
pub const max_consecutive_failures: u32 = 3;
pub const cooldown_ms: u64 = 5 * 60 * 1000;

pub fn effectiveWindow(context_window: u64, max_output: u64) u64 {
    const reserved = @min(max_output, max_output_tokens_for_summary);
    const effective = if (context_window > reserved) context_window - reserved else 0;
    return @max(effective, reserved + autocompact_floor_buffer_tokens);
}

pub fn threshold(context_window: u64, max_output: u64) u64 {
    const effective = effectiveWindow(context_window, max_output);
    const above = if (effective > autocompact_buffer_tokens) effective - autocompact_buffer_tokens else 0;
    const buffer = @min(autocompact_buffer_tokens, @max(autocompact_floor_buffer_tokens, above));
    return effective - buffer;
}

pub const image_tokens: usize = 1500;
pub const image_chars: usize = image_tokens * 4;

pub fn estimateTokens(chars: usize) u64 {
    return (@as(u64, chars) + 2) / 4;
}

pub const Tracker = struct {
    failures: u32 = 0,
    next_retry_ms: u64 = 0,
    turns_since_compact: u32 = min_turns_between_autocompacts,

    pub fn shouldCompact(self: *Tracker, tokens: u64, limit: u64, now_ms: u64, forced: bool) bool {
        if (!forced and tokens < limit) {
            self.failures = 0;
            return false;
        }
        if (!forced and self.turns_since_compact < min_turns_between_autocompacts) return false;
        if (self.failures >= max_consecutive_failures) {
            if (now_ms < self.next_retry_ms) return false;
            self.failures = max_consecutive_failures - 1;
        }
        return true;
    }

    pub fn recordSuccess(self: *Tracker) void {
        self.failures = 0;
        self.next_retry_ms = 0;
        self.turns_since_compact = 0;
    }

    pub fn recordFailure(self: *Tracker, now_ms: u64) void {
        self.failures = @min(self.failures + 1, max_consecutive_failures);
        self.next_retry_ms = now_ms + cooldown_ms;
    }

    pub fn recordTurn(self: *Tracker) void {
        self.turns_since_compact +|= 1;
    }
};

pub const compact_prompt =
    \\You are performing a CONTEXT CHECKPOINT COMPACTION. Create a handoff summary for another LLM that will resume the task.
    \\
    \\Include:
    \\- Current progress and key decisions made
    \\- Important context, constraints, or user preferences
    \\- What remains to be done (clear next steps)
    \\- Any critical data, examples, or references needed to continue
    \\
    \\Be concise, structured, and focused on helping the next LLM seamlessly continue the work.
;

pub const summary_prefix = "Another language model started to solve this problem and produced a summary of its thinking process. " ++
    "You also have access to the state of the tools that were used by that language model. " ++
    "Use this to build on the work that has already been done and avoid duplicating work. " ++
    "Here is the summary produced by the other language model, use the information in this summary to assist with your own analysis:";

pub fn summaryMessage(a: std.mem.Allocator, raw: []const u8) ![]u8 {
    return std.mem.concat(a, u8, &.{ summary_prefix, "\n", std.mem.trim(u8, raw, " \t\r\n") });
}

const testing = std.testing;

test "thresholds follow openclaude for the codex window" {
    try testing.expectEqual(@as(u64, 252_000), effectiveWindow(272_000, 128_000));
    try testing.expectEqual(@as(u64, 222_000), threshold(272_000, 128_000));
    try testing.expectEqual(@as(u64, 33_000), effectiveWindow(10_000, 128_000));
    try testing.expectEqual(@as(u64, 20_000), threshold(10_000, 128_000));
    try testing.expectEqual(@as(u64, 25), estimateTokens(99));
}

test "the breaker trips after three failures and opens half way after the cooldown" {
    var t = Tracker{};
    try testing.expect(!t.shouldCompact(100, 222_000, 0, false));
    try testing.expect(t.shouldCompact(230_000, 222_000, 0, false));
    t.recordFailure(0);
    t.recordFailure(1);
    t.recordFailure(2);
    try testing.expectEqual(@as(u32, 3), t.failures);
    try testing.expect(!t.shouldCompact(230_000, 222_000, 1000, false));
    try testing.expect(t.shouldCompact(230_000, 222_000, 2 + cooldown_ms, false));
    try testing.expectEqual(@as(u32, 2), t.failures);
    t.recordFailure(3 + cooldown_ms);
    try testing.expect(!t.shouldCompact(230_000, 222_000, 4 + cooldown_ms, false));
    t.recordSuccess();
    try testing.expect(!t.shouldCompact(230_000, 222_000, 5 + cooldown_ms, false));
    t.recordTurn();
    t.recordTurn();
    try testing.expect(t.shouldCompact(230_000, 222_000, 6 + cooldown_ms, false));
    t.recordSuccess();
    try testing.expect(t.shouldCompact(1, 222_000, 7 + cooldown_ms, true));
}

test "the summary follows the codex prefix" {
    const a = testing.allocator;
    const msg = try summaryMessage(a, "\n  1. Pedido: hola\n");
    defer a.free(msg);
    try testing.expect(std.mem.startsWith(u8, msg, summary_prefix ++ "\n"));
    try testing.expect(std.mem.endsWith(u8, msg, "assist with your own analysis:\n1. Pedido: hola"));
    try testing.expect(std.mem.startsWith(u8, compact_prompt, "You are performing a CONTEXT CHECKPOINT COMPACTION."));
    try testing.expect(std.mem.endsWith(u8, compact_prompt, "seamlessly continue the work."));
}
