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

const no_tools_preamble =
    \\CRITICAL: Respond with TEXT ONLY. Do NOT call any tools.
    \\
    \\- Do NOT use Read, Bash, Grep, Glob, Edit, Write, or ANY other tool.
    \\- You already have all the context you need in the conversation above.
    \\- Tool calls will be REJECTED and will waste your only turn — you will fail the task.
    \\- Your entire response must be plain text: an <analysis> block followed by a <summary> block.
    \\
    \\
;

const detailed_analysis_instruction_base =
    \\Before providing your final summary, wrap your analysis in <analysis> tags to organize your thoughts and ensure you've covered all necessary points. In your analysis process:
    \\
    \\1. Chronologically analyze each message and section of the conversation. For each section thoroughly identify:
    \\   - The user's explicit requests and intents
    \\   - Your approach to addressing the user's requests
    \\   - Key decisions, technical concepts and code patterns
    \\   - Specific details like:
    \\     - file names
    \\     - full code snippets
    \\     - function signatures
    \\     - file edits
    \\   - Errors that you ran into and how you fixed them
    \\   - Pay special attention to specific user feedback that you received, especially if the user told you to do something differently.
    \\2. Double-check for technical accuracy and completeness, addressing each required element thoroughly.
;

const base_compact_prompt =
    \\Your task is to create a detailed summary of the conversation so far, paying close attention to the user's explicit requests and your previous actions.
    \\This summary should be thorough in capturing technical details, code patterns, and architectural decisions that would be essential for continuing development work without losing context.
    \\
    \\
++ detailed_analysis_instruction_base ++
    \\
    \\
    \\Your summary should include the following sections:
    \\
    \\1. Primary Request and Intent: Capture all of the user's explicit requests and intents in detail
    \\2. Key Technical Concepts: List all important technical concepts, technologies, and frameworks discussed.
    \\3. Files and Code Sections: Enumerate specific files and code sections examined, modified, or created. Pay special attention to the most recent messages and include full code snippets where applicable and include a summary of why this file read or edit is important.
    \\4. Errors and fixes: List all errors that you ran into, and how you fixed them. Pay special attention to specific user feedback that you received, especially if the user told you to do something differently.
    \\5. Problem Solving: Document problems solved and any ongoing troubleshooting efforts.
    \\6. All user messages: List ALL user messages that are not tool results. These are critical for understanding the users' feedback and changing intent.
    \\7. Pending Tasks: Outline any pending tasks that you have explicitly been asked to work on.
    \\8. Current Work: Describe in detail precisely what was being worked on immediately before this summary request, paying special attention to the most recent messages from both user and assistant. Include file names and code snippets where applicable.
    \\9. Optional Next Step: List the next step that you will take that is related to the most recent work you were doing. IMPORTANT: ensure that this step is DIRECTLY in line with the user's most recent explicit requests, and the task you were working on immediately before this summary request. If your last task was concluded, then only list next steps if they are explicitly in line with the users request. Do not start on tangential requests or really old requests that were already completed without confirming with the user first.
    \\                       If there is a next step, include direct quotes from the most recent conversation showing exactly what task you were working on and where you left off. This should be verbatim to ensure there's no drift in task interpretation.
    \\
    \\Here's an example of how your output should be structured:
    \\
    \\<example>
    \\<analysis>
    \\[Your thought process, ensuring all points are covered thoroughly and accurately]
    \\</analysis>
    \\
    \\<summary>
    \\1. Primary Request and Intent:
    \\   [Detailed description]
    \\
    \\2. Key Technical Concepts:
    \\   - [Concept 1]
    \\   - [Concept 2]
    \\   - [...]
    \\
    \\3. Files and Code Sections:
    \\   - [File Name 1]
    \\      - [Summary of why this file is important]
    \\      - [Summary of the changes made to this file, if any]
    \\      - [Important Code Snippet]
    \\   - [File Name 2]
    \\      - [Important Code Snippet]
    \\   - [...]
    \\
    \\4. Errors and fixes:
    \\    - [Detailed description of error 1]:
    \\      - [How you fixed the error]
    \\      - [User feedback on the error if any]
    \\    - [...]
    \\
    \\5. Problem Solving:
    \\   [Description of solved problems and ongoing troubleshooting]
    \\
    \\6. All user messages:
++ " \n" ++
    \\    - [Detailed non tool use user message]
    \\    - [...]
    \\
    \\7. Pending Tasks:
    \\   - [Task 1]
    \\   - [Task 2]
    \\   - [...]
    \\
    \\8. Current Work:
    \\   [Precise description of current work]
    \\
    \\9. Optional Next Step:
    \\   [Optional Next step to take]
    \\
    \\</summary>
    \\</example>
    \\
    \\Please provide your summary based on the conversation so far, following this structure and ensuring precision and thoroughness in your response.
++ " \n" ++
    \\
    \\There may be additional summarization instructions provided in the included context. If so, remember to follow these instructions when creating the above summary. Examples of instructions include:
    \\<example>
    \\## Compact Instructions
    \\When summarizing the conversation focus on typescript code changes and also remember the mistakes you made and how you fixed them.
    \\</example>
    \\
    \\<example>
    \\# Summary instructions
    \\When you are using compact - please focus on test output and code changes. Include file reads verbatim.
    \\</example>
    \\
;

const no_tools_trailer = "\n\nREMINDER: Do NOT call any tools. Respond with plain text only — " ++
    "an <analysis> block followed by a <summary> block. " ++
    "Tool calls will be rejected and you will fail the task.";

pub const compact_prompt = no_tools_preamble ++ base_compact_prompt ++ no_tools_trailer;

pub const summary_intro = "This session is being continued from a previous conversation that ran out of context. The summary below covers the earlier portion of the conversation.\n\n";

const js_whitespace = " \t\n\r\x0b\x0c";

fn removeSpan(out: *std.ArrayListUnmanaged(u8), a: std.mem.Allocator, open: []const u8, close: []const u8, replacement: ?[]const u8) !void {
    const start = std.mem.indexOf(u8, out.items, open) orelse return;
    const end_rel = std.mem.indexOf(u8, out.items[start + open.len ..], close) orelse return;
    const content_start = start + open.len;
    const content_end = content_start + end_rel;
    const span_end = content_end + close.len;
    var piece = std.ArrayListUnmanaged(u8){};
    defer piece.deinit(a);
    if (replacement) |prefix| {
        try piece.appendSlice(a, prefix);
        try piece.appendSlice(a, std.mem.trim(u8, out.items[content_start..content_end], js_whitespace));
    }
    try out.replaceRange(a, start, span_end - start, piece.items);
}

pub fn formatSummary(a: std.mem.Allocator, raw: []const u8) ![]u8 {
    var text = std.ArrayListUnmanaged(u8){};
    defer text.deinit(a);
    try text.appendSlice(a, raw);
    try removeSpan(&text, a, "<analysis>", "</analysis>", null);
    try removeSpan(&text, a, "<summary>", "</summary>", "Summary:\n");
    var out = std.ArrayListUnmanaged(u8){};
    errdefer out.deinit(a);
    var newlines: usize = 0;
    for (text.items) |c| {
        if (c == '\n') {
            newlines += 1;
            continue;
        }
        if (newlines > 0) try out.appendNTimes(a, '\n', @min(newlines, 2));
        newlines = 0;
        try out.append(a, c);
    }
    const trimmed = std.mem.trim(u8, out.items, js_whitespace);
    const result = try a.dupe(u8, trimmed);
    out.deinit(a);
    return result;
}

pub fn summaryMessage(a: std.mem.Allocator, raw: []const u8) ![]u8 {
    const formatted = try formatSummary(a, raw);
    defer a.free(formatted);
    return std.mem.concat(a, u8, &.{ summary_intro, formatted });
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

test "summary drops the analysis and keeps the summary under a header" {
    const a = testing.allocator;
    const out = try formatSummary(a, "<analysis>\nthinking\n</analysis>\n\n\n<summary>\n  1. Pedido: hola\n\n\n\n2. Más  \n</summary>\n");
    defer a.free(out);
    try testing.expectEqualStrings("Summary:\n1. Pedido: hola\n\n2. Más", out);
    const msg = try summaryMessage(a, "plain text");
    defer a.free(msg);
    try testing.expect(std.mem.startsWith(u8, msg, summary_intro));
    try testing.expect(std.mem.endsWith(u8, msg, "plain text"));
}

test "compact prompt keeps the openclaude wording" {
    try testing.expect(std.mem.startsWith(u8, compact_prompt, "CRITICAL: Respond with TEXT ONLY."));
    try testing.expect(std.mem.indexOf(u8, compact_prompt, "6. All user messages: \n    - [Detailed") != null);
    try testing.expect(std.mem.indexOf(u8, compact_prompt, "thoroughness in your response. \n\nThere may be") != null);
    try testing.expect(std.mem.endsWith(u8, compact_prompt, "Include file reads verbatim.\n</example>\n\n\nREMINDER: Do NOT call any tools. Respond with plain text only — an <analysis> block followed by a <summary> block. Tool calls will be rejected and you will fail the task."));
}
